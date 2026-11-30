/* Music is streamed from a file into a ring buffer by the main thread (music_pump, called from
 * ps2.audio.update()); the mixer (main thread or the audio library's low-data callback thread) only
 * consumes the ring, so frame stalls of up to ~1.5 s no longer starve the output. */
#define RING 32768               /* samples, power of two (~1.5 s) */
#define PUMP_CHUNK 2048
#define FADE 96                  /* samples of fade at start / loop seam / end (~4 ms): removes clicks */
typedef struct {
    FILE *f;
    volatile int active;
    int paused, loop, eof;
    int vol;                     /* 0..256 */
    long pos, loopStart, loopEnd;/* producer file position, in samples */
    int rampIn;                  /* fade-in samples still to apply */
    int16_t ring[RING];
    volatile unsigned head, tail;/* write / read counters (not wrapped) */
} Music;
static Music mus;

static int audio_ok;
static int master_vol = 200; /* ~0.78: music plus effects clipped at full scale */
static unsigned long mixed_chunks, underruns, short_reads, music_starved, cb_fills;
static int16_t mixbuf[MIX_CHUNK];
static int last_avail, last_queued;
static int peak_level; /* max |sample| written since the last stats() call */

/* One lock serialises the mixer (two threads can run it) against state changes from Lua. */
static int mix_sema = -1;
static void lock(void) { if (mix_sema >= 0) WaitSema(mix_sema); }
static void unlock(void) { if (mix_sema >= 0) SignalSema(mix_sema); }

static void music_close(void)
{
    if (mus.f) fclose(mus.f);
    mus.f = NULL; mus.active = 0; mus.eof = 0; mus.head = mus.tail = 0;
}

/* main thread: top up the ring from the file */
static void music_pump(void)
{
    static int16_t tmp[PUMP_CHUNK];
    if (!mus.f || !mus.active) return;
    while (!mus.eof) {
        if (RING - (mus.head - mus.tail) < PUMP_CHUNK) break;
        long limit = mus.loopEnd;
        if (mus.pos >= limit) {
            if (!mus.loop) { mus.eof = 1; break; }
            mus.pos = mus.loopStart;
            fseek(mus.f, mus.pos * 2, SEEK_SET);
            mus.rampIn = FADE;
        }
        long want = limit - mus.pos;
        if (want > PUMP_CHUNK) want = PUMP_CHUNK;
        size_t got = fread(tmp, 2, (size_t)want, mus.f);
        if (got == 0) {
            short_reads++;
            if (!mus.loop) { mus.eof = 1; break; }
            mus.pos = mus.loopStart;
            fseek(mus.f, mus.pos * 2, SEEK_SET);
            break;
        }
        for (size_t i = 0; i < got; i++) {
            long rem = limit - (mus.pos + (long)i);   /* samples until the segment end */
            int g = 256;
            if (rem < FADE) g = (g * (int)rem) / FADE;                       /* fade out before the loop/end */
            if (mus.rampIn > 0) { g = (g * (FADE - mus.rampIn)) / FADE; mus.rampIn--; } /* fade in after start/wrap */
            mus.ring[(mus.head + i) & (RING - 1)] = (int16_t)((tmp[i] * g) >> 8);
        }
        mus.pos += (long)got;
        mus.head += (unsigned)got;
    }
}

/* caller holds the lock */
static void mix_chunk(int16_t *out, int n)
{
    int32_t acc[MIX_CHUNK];
    memset(acc, 0, sizeof(int32_t) * n);
    if (mus.active && !mus.paused) {
        for (int i = 0; i < n; i++) {
            if (mus.tail == mus.head) {
                if (mus.eof) mus.active = 0; else music_starved++;
                break;
            }
            acc[i] += (mus.ring[mus.tail & (RING - 1)] * mus.vol) >> 8;
            mus.tail++;
        }
    }
    for (int v = 0; v < MAX_VOICES; v++) {
        Voice *vo = &voices[v];
        if (!vo->active) continue;
        const Clip *c = &clips[vo->clip];
        for (int i = 0; i < n; i++) {
            if (vo->pos >= c->n) { vo->active = 0; break; }
            acc[i] += (c->pcm[vo->pos++] * vo->vol) >> 8;
        }
    }
    for (int i = 0; i < n; i++) {
        int32_t s = (acc[i] * master_vol) >> 8;
        out[i] = (int16_t)(s > 32767 ? 32767 : s < -32768 ? -32768 : s);
        { int a = out[i] < 0 ? -out[i] : out[i]; if (a > peak_level) peak_level = a; }
    }
}

/* caller holds the lock: queue chunks until the stream holds about TARGET_QUEUED_BYTES */
static int fill_queue(int *queued_io)
{
    int queued = audio_stream_get_queued_bytes();
    int wrote = 0;
    while (queued < TARGET_QUEUED_BYTES && wrote < 8) {
        if (audio_stream_get_free_bytes() < MIX_CHUNK * 2) break;
        mix_chunk(mixbuf, MIX_CHUNK);
        audio_stream_queue_pcm(mixbuf, MIX_CHUNK * 2);
        queued += MIX_CHUNK * 2;
        mixed_chunks++; wrote++;
    }
    if (queued_io) *queued_io = queued;
    return wrote;
}

/* runs on the audio library's thread when the queue drains to the threshold */
static void low_data_cb(void *user, int32_t queued_source_bytes)
{
    (void)user; (void)queued_source_bytes;
    lock();
    if (fill_queue(NULL)) cb_fills++;
    unlock();
}

