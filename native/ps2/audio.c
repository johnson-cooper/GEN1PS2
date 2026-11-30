/*
 * Pokemon Red PS2 port - native audio: audsrv output + small software mixer.
 *
 * Based on the Pokemon Gen 1 Recompilation Project by BOIS CLUB GAMES, LLC
 * (https://github.com/bryanthaboi/gen1recomp). Original PS2 code.
 *
 * Music, sound effects and cries are prerendered on the host (tools/ps2_asset_packer/render_audio.lua) as
 * raw 22050 Hz mono signed 16-bit PCM. Music is streamed from a file with optional loop points; short
 * effects are loaded into RAM. Everything is mixed here and queued to audsrv from the main loop
 * (ps2.audio.update(), once per frame).
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <kernel.h>
#include <sifrpc.h>
#include <loadfile.h>
#include <iopheap.h>
#include <sbv_patches.h>
#include <audio.h>
#include <time.h>

#include "lua.h"
#include "lauxlib.h"

#include "audio_irx.h"

#define RATE 22050
#define MIX_CHUNK 512            /* samples per audsrv write */
#define TARGET_QUEUED_BYTES 10240 /* keep about 230 ms queued (stream capacity is ~15 KB) */
#define MAX_VOICES 8
#define MAX_CLIPS 512
#define MUSIC_BUF 8192           /* samples per streaming read */

typedef struct { int16_t *pcm; int n; } Clip;
static Clip clips[MAX_CLIPS];
static int n_clips;
static size_t clip_bytes;

typedef struct { int active; int clip; unsigned pos; /* 16.16 fixed point */ unsigned step; int vol; unsigned serial; } Voice;
static Voice voices[MAX_VOICES];
static unsigned voice_serial;

/* Music is streamed from a file into a ring buffer by the main thread (music_pump, called from
 * ps2.audio.update()); the mixer (main thread or the audio library's low-data callback thread) only
 * consumes the ring, so frame stalls of up to ~1.5 s no longer starve the output. */
#define RING 32768               /* samples, power of two (~1.5 s) */
#define PUMP_CHUNK 4096          /* bigger reads: fewer file RPCs per second of audio */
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
static int last_avail, last_queued;
static unsigned long probe_bytes, probe_us;
static int peak_level; /* max |sample| written since the last stats() call */

/* One lock serialises the mixer (two threads can run it) against state changes from Lua. */
static int mix_sema = -1;
static int q_sema = -1; /* serializes all audio-library stream calls (they are RPCs and not reentrant); held only by the thread using the stream */
static void lock(void) { if (mix_sema >= 0) WaitSema(mix_sema); }
static void unlock(void) { if (mix_sema >= 0) SignalSema(mix_sema); }

static void music_close(void)
{
    if (mus.f) fclose(mus.f);
    mus.f = NULL; mus.active = 0; mus.eof = 0; mus.head = mus.tail = 0;
}

/* main thread: top up the ring from the file */
static void music_pump_n(int max_chunks)
{
    static int16_t tmp[PUMP_CHUNK];
    if (!mus.f || !mus.active) return;
    while (!mus.eof && max_chunks-- > 0) { /* each fread is a host-file RPC (about 5 ms): bound the work done in any one frame */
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

static void music_pump(void) { music_pump_n(1); }        /* per-frame top-up: at most one chunk */
static void music_prefill(void) { music_pump_n(8); }   /* music start: fill ~0.7 s before playing */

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
            unsigned idx = vo->pos >> 16;
            if (idx >= (unsigned)c->n) { vo->active = 0; break; }
            int frac = (int)(vo->pos & 0xFFFF);
            int s0 = c->pcm[idx], s1 = (idx + 1 < (unsigned)c->n) ? c->pcm[idx + 1] : s0;
            int s = s0 + (((s1 - s0) * frac) >> 16); /* linear interpolation for pitch-shifted playback */
            acc[i] += (s * vo->vol) >> 8;
            vo->pos += vo->step;
        }
    }
    for (int i = 0; i < n; i++) {
        int32_t s = (acc[i] * master_vol) >> 8;
        out[i] = (int16_t)(s > 32767 ? 32767 : s < -32768 ? -32768 : s);
        { int a = out[i] < 0 ? -out[i] : out[i]; if (a > peak_level) peak_level = a; }
    }
}

/* Only the main thread touches the audio stream. A fill from the library's low-data callback thread took 0.7-1.0 s to finish under
   PCSX2 (that thread is starved by the main thread, and its RPCs wait on it), so the stream ran dry about once a second; the callback is
   no longer registered. The queue holds about 15 KB (340 ms); ps2.audio.update() runs every 4th frame (67 ms) and tops it up in ONE
   call when it is below LOW_WATER, so a stall of up to about 150 ms cannot empty it. `queued` is the current queued byte count. */
#define LOW_WATER 8192
#define HIGH_WATER 14336
static int16_t bigbuf[MIX_CHUNK * 16];

static void audio_thread(void *arg);
extern void *_gp;
static char audio_stack[16 * 1024] __attribute__((aligned(16)));

/* ---- Lua API ---- */
static int a_init(lua_State *L)
{
    if (audio_ok) { lua_pushboolean(L, 1); return 1; }
    SifInitIopHeap(); /* required before SifExecModuleBuffer */
    SifLoadFileInit();
    sbv_patch_enable_lmb(); /* LoadModuleBuffer support on the stock BIOS LOADFILE */
    sbv_patch_disable_prefix_check();
    int libsd = SifLoadModule("rom0:LIBSD", 0, NULL);
    int ret = 0;
    int id = SifExecModuleBuffer(audio_irx, size_audio_irx, 0, NULL, &ret);
    printf("[audio] LIBSD id=%d audio.irx id=%d ret=%d\n", libsd, id, ret);
    int rc = audio_init();
    if (rc < 0) {
        lua_pushboolean(L, 0);
        lua_pushfstring(L, "audio_init failed: %d", rc);
        return 2;
    }
    audio_stream_format_t fmt;
    fmt.sample_rate_hz = RATE; fmt.bits_per_sample = 16; fmt.channel_count = 1;
    rc = audio_stream_start(&fmt);
    if (rc < 0) {
        lua_pushboolean(L, 0);
        lua_pushfstring(L, "audio_stream_start failed: %d", rc);
        return 2;
    }
    audio_stream_set_volume(100);
    { ee_sema_t sema; memset(&sema, 0, sizeof sema); sema.init_count = 1; sema.max_count = 1; mix_sema = CreateSema(&sema); }
    { ee_sema_t sema; memset(&sema, 0, sizeof sema); sema.init_count = 1; sema.max_count = 1; q_sema = CreateSema(&sema); }
    audio_ok = 1;
    { /* start the audio worker thread (priority just above the calling thread's) */
        ee_thread_status_t st; ee_thread_t th; memset(&th, 0, sizeof th);
        /* the main thread runs at priority 1, the highest a program can use: a worker below it only runs while the main thread waits for
           vsync, which made its stream RPCs take 0.2-1 s. Move the main thread to 3 and put the worker at 2 (still above library threads). */
        int prio = 2;
        ReferThreadStatus(GetThreadId(), &st);
        if (st.current_priority < 3) ChangeThreadPriority(GetThreadId(), 3);
        th.func = (void *)audio_thread; th.stack = audio_stack; th.stack_size = sizeof audio_stack; th.gp_reg = &_gp; th.initial_priority = prio;
        int tid = CreateThread(&th);
        if (tid >= 0) StartThread(tid, NULL);
        printf("[audio] worker thread id=%d priority=%d main=%d\n", tid, prio, st.current_priority);
    }
    rc = 0; /* no low-data callback (see the comment above LOW_WATER) */
    printf("[audio] low-data callback registered: rc=%d, sema=%d\n", rc, mix_sema);
    { /* the callback thread may already be using the stream: take the stream mutex for this RPC (concurrent RPCs crashed in libsif) */
        int fb; WaitSema(q_sema); fb = audio_stream_get_free_bytes(); SignalSema(q_sema);
        printf("[audio] stream ready: %d Hz mono 16-bit, free=%d bytes\n", RATE, fb); }
    lua_pushboolean(L, 1);
    return 1;
}

static int a_load(lua_State *L)
{
    const char *path = luaL_checkstring(L, 1);
    if (n_clips >= MAX_CLIPS) { lua_pushnil(L); lua_pushstring(L, "clip table full"); return 2; }
    FILE *f = fopen(path, "rb");
    if (!f) { lua_pushnil(L); lua_pushfstring(L, "cannot open %s", path); return 2; }
    fseek(f, 0, SEEK_END);
    long bytes = ftell(f);
    fseek(f, 0, SEEK_SET);
    int16_t *pcm = malloc(bytes > 0 ? (size_t)bytes : 2);
    if (!pcm) { fclose(f); lua_pushnil(L); lua_pushstring(L, "out of memory"); return 2; }
    size_t got = fread(pcm, 1, (size_t)bytes, f);
    fclose(f);
    clips[n_clips].pcm = pcm; clips[n_clips].n = (int)(got / 2);
    clip_bytes += got;
    lua_pushinteger(L, ++n_clips);
    lua_pushinteger(L, (lua_Integer)(got / 2));
    return 2;
}

static int a_play(lua_State *L)
{
    int clip = (int)luaL_checkinteger(L, 1);
    if (clip < 1 || clip > n_clips) return luaL_error(L, "bad clip %d", clip);
    double vol = luaL_optnumber(L, 2, 1.0);
    double rate = luaL_optnumber(L, 3, 1.0);
    if (rate < 0.25) rate = 0.25; else if (rate > 4.0) rate = 4.0;
    lock();
    int slot = -1;
    for (int v = 0; v < MAX_VOICES; v++) if (!voices[v].active) { slot = v; break; }
    if (slot < 0) { /* steal the voice that has played the longest */
        int best = 0;
        for (int v = 1; v < MAX_VOICES; v++) if (voices[v].pos > voices[best].pos) best = v;
        slot = best;
    }
    Voice *vo = &voices[slot];
    vo->active = 1; vo->clip = clip - 1; vo->pos = 0; vo->step = (unsigned)(rate * 65536.0); vo->vol = (int)(vol * 256.0);
    vo->serial = ++voice_serial;
    unlock();
    lua_pushinteger(L, (lua_Integer)vo->serial * MAX_VOICES + slot + 1);
    return 1;
}
static Voice *voice_from(lua_State *L, int arg)
{
    lua_Integer h = luaL_checkinteger(L, arg);
    if (h < 1) return NULL;
    int slot = (int)((h - 1) % MAX_VOICES);
    unsigned serial = (unsigned)((h - 1) / MAX_VOICES);
    Voice *vo = &voices[slot];
    return (vo->serial == serial) ? vo : NULL;
}
static int a_stop(lua_State *L) { Voice *v = voice_from(L, 1); if (v) v->active = 0; return 0; }
static int a_playing(lua_State *L) { Voice *v = voice_from(L, 1); lua_pushboolean(L, v && v->active); return 1; }
static int a_volume(lua_State *L) { Voice *v = voice_from(L, 1); if (v) v->vol = (int)(luaL_checknumber(L, 2) * 256.0); return 0; }

/* music(path, total, loopStart, loopEnd, loop, vol): loopEnd <= 0 means "whole file" */
static int a_music(lua_State *L)
{
    const char *path = luaL_checkstring(L, 1);
    long total = (long)luaL_checkinteger(L, 2);
    long ls = (long)luaL_optinteger(L, 3, 0), le = (long)luaL_optinteger(L, 4, 0);
    int loop = lua_toboolean(L, 5);
    double vol = luaL_optnumber(L, 6, 1.0);
    FILE *f = fopen(path, "rb");
    lock();
    music_close();
    if (!f) { unlock(); lua_pushboolean(L, 0); lua_pushfstring(L, "cannot open %s", path); return 2; }
    mus.f = f; mus.paused = 0; mus.loop = loop; mus.eof = 0;
    mus.vol = (int)(vol * 256.0);
    mus.loopStart = ls < 0 ? 0 : ls;
    mus.loopEnd = (le > 0 && le <= total) ? le : total;
    mus.pos = 0; mus.rampIn = FADE;
    mus.head = mus.tail = 0;
    mus.active = 1;
    unlock();
    music_prefill(); /* prefill the ring */
    lua_pushboolean(L, 1);
    return 1;
}
static int a_music_stop(lua_State *L) { (void)L; lock(); music_close(); unlock(); return 0; }
static int a_music_playing(lua_State *L) { lua_pushboolean(L, mus.active); return 1; }
static int a_music_volume(lua_State *L) { mus.vol = (int)(luaL_checknumber(L, 1) * 256.0); return 0; }
static int a_music_pause(lua_State *L) { mus.paused = lua_toboolean(L, 1); return 0; }
static int a_master(lua_State *L) { master_vol = (int)(luaL_checknumber(L, 1) * 256.0); return 0; }

/* The audio worker thread: the only user of the stream after init. Each stream RPC takes about 5-10 ms during which the calling thread
   just waits, so it must not be the main thread (that made every refill a missed vsync). A thread owned by the audio library
   (the low-data callback) is not an option either: it is scheduled so late that its refills took 0.7-1.0 s. This thread runs at a
   priority just above the main thread and sleeps in DelayThread between ticks. */
#include <delaythread.h>
static void audio_thread(void *arg)
{
    (void)arg;
    double est = 0; clock_t est_t = clock(); int est_ok = 0, ticks = 0;
    for (;;) {
        DelayThread(20000);
        clock_t now = clock();
        if (est_ok) est -= (double)(now - est_t) * (RATE * 2.0) / (double)CLOCKS_PER_SEC;
        est_t = now;
        if (!est_ok || est <= 0 || ++ticks >= 100) { /* the stream drains at exactly RATE*2 bytes/s: only resync with the real level now and then */
            int queued = audio_stream_get_queued_bytes();
            last_queued = queued;
            if (queued <= 0) underruns++;
            est = queued > 0 ? queued : 0; est_ok = 1; ticks = 0;
        }
        if (est < LOW_WATER) {
            int n = 0;
            while (est + (n + 1) * MIX_CHUNK * 2 <= HIGH_WATER && n < 16) n++;
            if (n > 0) {
                clock_t a = clock();
                lock();
                for (int i = 0; i < n; i++) mix_chunk(bigbuf + i * MIX_CHUNK, MIX_CHUNK);
                unlock();
                int rc = audio_stream_queue_pcm(bigbuf, n * MIX_CHUNK * 2);
                if (rc < 0) rc = 0;
                est += rc; mixed_chunks += (unsigned)n;
                if (rc < n * MIX_CHUNK * 2) est_ok = 0; /* the stream was fuller than we thought: resync next tick */
                probe_bytes++; probe_us += (unsigned long)((clock() - a) * 1000000.0 / CLOCKS_PER_SEC);
            }
        }
    }
}

static int a_update(lua_State *L)
{
    if (!audio_ok) { lua_pushinteger(L, 0); return 1; }
    /* main thread: keep the music ring at least 3/4 full (about 1.1 s) however slow the frames are. This used to read ONE chunk per call and
       was called every 4th frame, which only keeps up at 60 fps: below about 22 fps the ring drained and the music chopped. */
    for (int n = 0; n < 3 && mus.active && !mus.eof && (mus.head - mus.tail) < (RING * 3 / 4); n++) {
        unsigned before = mus.head;
        music_pump_n(1);
        if (mus.head == before) break;      /* nothing read (loop seam / end of file): try again next call */
    }
    lua_pushinteger(L, 0);
    return 1;
}

static int a_stats(lua_State *L)
{
    lua_pushinteger(L, (lua_Integer)mixed_chunks);
    lua_pushinteger(L, (lua_Integer)underruns);
    lua_pushinteger(L, n_clips);
    lua_pushinteger(L, (lua_Integer)clip_bytes);
    lua_pushinteger(L, (lua_Integer)short_reads);
    lua_pushboolean(L, audio_ok);
    lua_pushinteger(L, last_avail);
    lua_pushinteger(L, last_queued);
    lua_pushinteger(L, peak_level); peak_level = 0;
    lua_pushinteger(L, (lua_Integer)music_starved);
    lua_pushinteger(L, (lua_Integer)cb_fills);
    lua_pushinteger(L, (lua_Integer)probe_bytes);
    lua_pushinteger(L, (lua_Integer)probe_us);
    return 13;
}

static const luaL_Reg audio_fns[] = {
    {"init", a_init}, {"load", a_load}, {"play", a_play}, {"stop", a_stop}, {"playing", a_playing},
    {"volume", a_volume}, {"music", a_music}, {"music_stop", a_music_stop}, {"music_playing", a_music_playing},
    {"music_volume", a_music_volume}, {"music_pause", a_music_pause}, {"master", a_master},
    {"update", a_update}, {"stats", a_stats}, {NULL, NULL}};

/* expects the `ps2` table on top of the stack; adds ps2.audio */
void ps2audio_register(lua_State *L)
{
    luaL_newlib(L, audio_fns);
    lua_setfield(L, -2, "audio");
}
