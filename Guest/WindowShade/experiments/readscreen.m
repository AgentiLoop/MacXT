#import <appkit/appkit.h>
#import <dpsclient/wraps.h>
#import <libc.h>
#import <stdarg.h>
#import "wswraps.h"
static void LOG(const char *f, ...) { va_list a; va_start(a, f); vfprintf(stderr, f, a); va_end(a); }
static void ERR(const char *what, int code, const void *data2)
{
    LOG("%s: exception code %d\n", what, code);
    if (code == dps_err_ps) { DPSPrintError(stderr, (DPSBinObjSeq)data2); LOG("\n"); }
}
#define TRY(what, stmt) NX_DURING stmt; NXPing(); LOG("%s ok\n", what); NX_HANDLER ERR(what, NXLocalHandler.code, NXLocalHandler.data2); NX_ENDHANDLER
static void dump(const char *what, id view, float w, float h)
{
    NXRect r; id rep; unsigned char *d; int i, n, hist[256];
    NXSetRect(&r, 0, 0, w, h);
    [view lockFocus];
    rep = [[NXBitmapImageRep alloc] initData:NULL fromRect:&r];
    [view unlockFocus];
    if (!rep) { LOG("%s: no rep\n", what); return; }
    d = [rep data]; n = [rep bytesPerRow] * [rep pixelsHigh];
    for (i = 0; i < 256; i++) hist[i] = 0;
    for (i = 0; i < n; i++) hist[d[i]]++;
    LOG("%s: bps %d spp %d bpr %d %dx%d first:", what, [rep bitsPerSample], [rep samplesPerPixel], [rep bytesPerRow], [rep pixelsWide], [rep pixelsHigh]);
    for (i = 0; i < 16 && i < n; i++) LOG(" %02x", d[i]);
    LOG("  hist:");
    for (i = 0; i < 256; i++) if (hist[i]) LOG(" %02x=%d", i, hist[i]);
    LOG("\n");
    [rep free];
}
int main(int argc, char **argv)
{
    int j, n = 0, lv, ow, len, v, win = 0;
    float bx, by, bw, bh, x = 0, y = 0, w = 0, h = 0;
    char ty[64];
    NXRect t; id nr, grab, buf;
    freopen("/ws/exp.log", "w", stderr); setbuf(stderr, 0);
    [Application new];
    TRY("count", WScount(&n));
    for (j = 0; j < n; j++) {
        len = v = -1; strcpy(ty, "?");
        TRY("nth", WSnth(n, j, &len, ty, &v));
        if (strcmp(ty, "integertype")) continue;
        TRY("info", WSlevel(v, &lv); WSowner(v, &ow); WSbounds(v, &bx, &by, &bw, &bh));
        if (!win && lv == 0 && 420 >= bx && 420 < bx + bw && 821 >= by && 821 < by + bh) { win = v; x = bx; y = by; w = bw; h = bh; }
    }
    LOG("target %d  %g %g %g %g depth limit default\n", win, x, y, w, h);
    if (!win) return 1;
    sleep(20);
    NXSetRect(&t, 600, 100, 100, 30);
    nr = [[Window alloc] initContent:&t style:NX_PLAINSTYLE backing:NX_NONRETAINED buttonMask:0 defer:NO];
    [nr orderFront:nil];
    [[nr contentView] lockFocus]; NXSetRect(&t, 0, 0, 50, 30); PSsetgray(0); NXRectFill(&t); NXSetRect(&t, 50, 0, 50, 30); PSsetgray(0.333); NXRectFill(&t); [[nr contentView] unlockFocus]; NXPing();
    dump("own nonretained (black|darkgrey)", [nr contentView], 100, 30);
    NXSetRect(&t, 600, 200, 100, 30);
    buf = [[Window alloc] initContent:&t style:NX_PLAINSTYLE backing:NX_BUFFERED buttonMask:0 defer:NO];
    [buf orderFront:nil];
    [[buf contentView] lockFocus]; NXSetRect(&t, 0, 0, 50, 30); PSsetgray(0); NXRectFill(&t); NXSetRect(&t, 50, 0, 50, 30); PSsetgray(0.333); NXRectFill(&t); [[buf contentView] unlockFocus]; [buf flushWindow]; NXPing();
    dump("own buffered (black|darkgrey)", [buf contentView], 100, 30);
    NXSetRect(&t, x, y + h - 23, w, 23);
    grab = [[Window alloc] initContent:&t style:NX_PLAINSTYLE backing:NX_NONRETAINED buttonMask:0 defer:NO];
    TRY("autofill off", PSsetautofill(NO, [grab windowNum]));
    [grab orderFront:nil]; NXPing();
    dump("grab over target title", [grab contentView], w, 23);
    sleep(40);
    LOG("end\n");
    return 0;
}
