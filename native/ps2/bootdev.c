/* Boot-device support: the ELF can be launched from host:, mc0:/mc1:, mass: (USB / mx4sio / BDM), mmce0:/mmce1:, hdd, cdrom0:
 * and still finds its runtime/, upstream/, mods/ and bake/ next to itself.
 *
 *  - bootdev_detect() derives the device and directory from argv[0] (falling back to getcwd()).
 *  - bootdev_prepare() resets the IOP (everything except host:, which PCSX2 needs untouched) and loads the drivers
 *    the device needs from IRXs embedded in the ELF, so it works no matter what loader started us.
 *  - bootdev_root() is the asset root used by ps2.root; it probes the boot directory first, then the same directory on the
 *    other devices, so an ELF started from a memory card can still use assets on USB/MMCE.
 */
#define NEWLIB_PORT_AWARE   /* only fileXioInit() is called directly; all file access goes through libc */
#include <stdio.h>
#include <dirent.h>
#include <string.h>
#include <stdlib.h>
#include <unistd.h>
#include <kernel.h>
#include <sifrpc.h>
#include <loadfile.h>
#include <iopcontrol.h>
#include <iopheap.h>
#include <sbv_patches.h>
#include <fileXio_rpc.h>

#include "iomanx_irx.h"
#include "filexio_irx.h"
#include "bdm_irx.h"
#include "bdmfs_fatfs_irx.h"
#include "usbd_irx.h"
#include "usbmass_bd_irx.h"
#include "mmceman_irx.h"

#include "bootdev.h"

char bootdev_name[24] = "host:";   /* "host:", "mass:", "mmce0:", "mc0:", "cdrom0:", "hdd0:" ... */
char bootdev_dir[200] = "";        /* directory of the ELF on that device, no trailing slash ("/apps/red") */

static int g_fx_ready, g_mass_loaded, g_mmce_loaded;

int bootdev_is_host(void) { return !strcmp(bootdev_name, "host:"); }

static void split_path(const char *full)
{
    const char *colon = strchr(full, ':');
    if (!colon) return;
    size_t dn = (size_t)(colon - full) + 1;
    if (dn >= sizeof bootdev_name) dn = sizeof bootdev_name - 1;
    memcpy(bootdev_name, full, dn); bootdev_name[dn] = 0;
    const char *p = colon + 1;
    char tmp[sizeof bootdev_dir];
    snprintf(tmp, sizeof tmp, "%s", p);
    for (char *c = tmp; *c; c++) if (*c == '\\') *c = '/';
    char *semi = strchr(tmp, ';'); if (semi) *semi = 0;   /* cdrom0:\FILE.ELF;1 */
    char *slash = strrchr(tmp, '/');
    if (slash) *slash = 0; else tmp[0] = 0;                /* "mass:pokered.elf" -> directory is the device root */
    snprintf(bootdev_dir, sizeof bootdev_dir, "%s", tmp);
    size_t n = strlen(bootdev_dir);
    while (n && bootdev_dir[n - 1] == '/') bootdev_dir[--n] = 0;
}

void bootdev_detect(int argc, char **argv)
{
    char cwd[256];
    if (argc > 0 && argv && argv[0] && strchr(argv[0], ':')) { split_path(argv[0]); return; }
    /* launched without a device in argv[0] (some loaders): the libc cwd is initialised from the ELF's path */
    if (getcwd(cwd, sizeof cwd) && strchr(cwd, ':')) {
        char probe[sizeof cwd + 8];
        snprintf(probe, sizeof probe, "%s/x", cwd);
        split_path(probe);
    }
}

/* ---- IOP / driver loading ---- */
static int load_buf(const char *name, void *irx, unsigned size, int arglen, const char *args)
{
    int ret = 0;
    int id = SifExecModuleBuffer(irx, size, arglen, args, &ret);
    printf("[boot] %-12s id=%d ret=%d\n", name, id, ret);
    return id;
}

static void iop_reset(void)
{
    SifInitRpc(0);
    while (!SifIopReset("", 0)) {}
    while (!SifIopSync()) {}
    SifInitRpc(0);
    SifLoadFileInit();
    SifInitIopHeap();
    sbv_patch_enable_lmb();             /* SifExecModuleBuffer on the stock BIOS */
    sbv_patch_disable_prefix_check();
}

static void load_fileio(void)
{
    if (g_fx_ready) return;
    load_buf("iomanX", iomanx_irx, size_iomanx_irx, 0, NULL);
    load_buf("fileXio", filexio_irx, size_filexio_irx, 0, NULL);
    int rc = fileXioInit();
    printf("[boot] fileXioInit rc=%d\n", rc);
    g_fx_ready = rc >= 0;
}

static void load_mass(void)
{
    if (g_mass_loaded) return;
    load_fileio();
    load_buf("bdm", bdm_irx, size_bdm_irx, 0, NULL);
    load_buf("bdmfs_fatfs", bdmfs_fatfs_irx, size_bdmfs_fatfs_irx, 0, NULL);
    load_buf("usbd", usbd_irx, size_usbd_irx, 0, NULL);
    load_buf("usbmass_bd", usbmass_bd_irx, size_usbmass_bd_irx, 0, NULL);
    /* mx4sio_bd is deliberately not loaded: it blocks forever in its start routine when no adapter is on SIO2 (hung PCSX2 and real
       consoles). mmceman has the same SIO2 probing, so it is only loaded when we were actually booted from an MMCE. */
    g_mass_loaded = 1;
}

static void load_mmce(void)
{
    if (g_mmce_loaded) return;
    load_fileio();
    SifLoadModule("rom0:SIO2MAN", 0, NULL);   /* mmceman talks over SIO2 */
    load_buf("mmceman", mmceman_irx, size_mmceman_irx, 0, NULL);
    g_mmce_loaded = 1;
}

static int dev_is(const char *p) { return !strncmp(bootdev_name, p, strlen(p)); }

static int path_exists(const char *path)
{
    DIR *d = opendir(path);
    if (d) { closedir(d); return 1; }
    FILE *f = fopen(path, "rb");
    if (f) { fclose(f); return 1; }
    return 0;
}

/* USB sticks enumerate a second or two after usbd comes up: wait (bounded) for the boot device to answer. */
static void wait_ready(const char *dev)
{
    char root[40];
    snprintf(root, sizeof root, "%s/", dev);
    for (int i = 0; i < 150; i++) {          /* up to ~15 s */
        if (path_exists(root)) { printf("[boot] %s ready after %d ms\n", dev, i * 100); return; }
        usleep(100 * 1000);
    }
    printf("[boot] %s did not answer (continuing)\n", dev);
}

void bootdev_prepare(void)
{
    if (bootdev_is_host() || dev_is("cdrom") || dev_is("mc")) {
        /* host: must keep PCSX2's IOP as is; discs and memory cards are covered by the BIOS modules main() loads.
           Still bring the removable devices up so assets can live on them. */
        if (!bootdev_is_host()) load_mass();
        return;
    }
    iop_reset();
    SifLoadModule("rom0:SIO2MAN", 0, NULL);
    if (dev_is("mmce")) load_mmce();
    if (dev_is("mass") || dev_is("usb") || dev_is("hdd") || dev_is("mx4sio")) load_mass();
    if (!dev_is("mmce")) load_mass();   /* USB can hold assets/saves when booted from elsewhere; MMCE is only touched when booted from it */
    {
        char dev[sizeof bootdev_name];
        snprintf(dev, sizeof dev, "%s", bootdev_name);
        wait_ready(dev);
    }
}

/* Used by ps2.restart(): reset the IOP and bring the boot device back so LoadExecPS2 can read the ELF. */
void bootdev_prepare_restart(void)
{
    g_fx_ready = g_mass_loaded = g_mmce_loaded = 0;
    if (bootdev_is_host() || dev_is("cdrom") || dev_is("mc")) {
        iop_reset();
        return;
    }
    bootdev_prepare();
}

/* Pick the asset root: the boot directory if it holds runtime/bootstrap.lua, otherwise the same directory on another device. */
const char *bootdev_root(char *out, size_t cap)
{
    static const char *others[] = { "mass:", "mmce0:", "mmce1:", "mc0:", "mc1:", NULL };
    char probe[320];
    if (bootdev_is_host()) { snprintf(out, cap, "host:"); return out; }

    snprintf(out, cap, "%s%s", bootdev_name, bootdev_dir);
    snprintf(probe, sizeof probe, "%s/runtime/bootstrap.lua", out);
    if (path_exists(probe)) { printf("[boot] assets: %s\n", out); return out; }

    for (int i = 0; others[i]; i++) {
        if (!strcmp(others[i], bootdev_name)) continue;
        char cand[256];
        snprintf(cand, sizeof cand, "%s%s", others[i], bootdev_dir);
        snprintf(probe, sizeof probe, "%s/runtime/bootstrap.lua", cand);
        if (path_exists(probe)) { snprintf(out, cap, "%s", cand); printf("[boot] assets found on %s\n", out); return out; }
    }
    snprintf(out, cap, "%s%s", bootdev_name, bootdev_dir);
    printf("[boot] no assets found; using %s\n", out);
    return out;
}
