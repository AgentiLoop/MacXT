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
static int win;
static float x, y, w, h;
static id shade;
static int shaded, gshade;
static void doShade(void)
{
    int g=-1,cw=-1,fw=-1; float a=-1,b=-1,c=-1,d=-1;
    NXRect r;
    if (!shade) {
        NXSetRect(&r, x, y + h - 23, w, 23);
        shade = [[Window alloc] initContent:&r style:NX_PLAINSTYLE backing:NX_BUFFERED buttonMask:0 defer:NO];
        [shade setDepthLimit:NX_TwelveBitRGBDepth];
        NXConvertWinNumToGlobal([shade windowNum], (unsigned int *)&gshade);
        LOG("shade local %d global %d\n", [shade windowNum], gshade);
    }
    {
        NXRect t; id nr; int gnr = -1;
        NXSetRect(&t, x, y + h - 23 - 40, 100, 30);
        nr = [[Window alloc] initContent:&t style:NX_PLAINSTYLE backing:NX_NONRETAINED buttonMask:0 defer:NO];
        [nr orderFront:nil];
        NXConvertWinNumToGlobal([nr windowNum], (unsigned int *)&gnr);
        [[nr contentView] lockFocus]; NXSetRect(&t, 0, 0, 50, 30); PSsetgray(0); NXRectFill(&t); NXSetRect(&t, 50, 0, 50, 30); PSsetgray(0.333); NXRectFill(&t); [[nr contentView] unlockFocus]; NXPing();
        LOG("nonretained local %d global %d\n", [nr windowNum], gnr);
        TRY("grab", [[shade contentView] lockFocus]; WSfrom(gnr, 0, 0, 100, 23, 0, 0, 1); WSfrom(win, 100, h - 23, w - 100, 23, 100, 0, 1); [[shade contentView] unlockFocus]);
    }
    LOG("grab win %d bounds %g %g %g %g cur %d foreign-cur %d\n", g, a, b, c, d, cw, fw);
    TRY("shade front", WSorder(NX_ABOVE, win, gshade); [shade flushWindow]);
    TRY("order out target", WSorder(NX_OUT, 0, win));
    shaded = 1;
    LOG("shaded, ours %d\n", [shade windowNum]);
}
static void doUnshade(void)
{
    TRY("order in target", WSorder(NX_ABOVE, gshade, win));
    TRY("shade out", WSorder(NX_OUT, 0, gshade));
    shaded = 0;
    LOG("unshaded\n");
}
int main(int argc, char **argv)
{
    int i, j, n = 0, lv, ow, len, v, down, was = 0, last = -100, myowner = -1;
    float bx, by, bw, bh, mx, my;
    char ty[64];
    freopen("/ws/exp.log", "w", stderr); setbuf(stderr, 0);
    [Application new];
    TRY("count", WScount(&n)); LOG("count %d\n", n);
    for (j = 0; j < n; j++) {
        len = v = -1; strcpy(ty, "?");
        TRY("nth", WSnth(n, j, &len, ty, &v));
        if (strcmp(ty, "integertype")) continue;
        lv = ow = -1; bx = by = bw = bh = -1;
        TRY("info", WSlevel(v, &lv); WSowner(v, &ow); WSbounds(v, &bx, &by, &bw, &bh));
        LOG("win %d level %d owner %d  %g %g %g %g\n", v, lv, ow, bx, by, bw, bh);
        if (!win && lv == 0 && 420 >= bx && 420 < bx + bw && 821 >= by && 821 < by + bh) { win = v; x = bx; y = by; w = bw; h = bh; }
    }
    LOG("target %d  %g %g %g %g\n", win, x, y, w, h);
    if (!win) return 1;
    sleep(20);
    doShade();
    sleep(30);
    doUnshade();
    for (i = 0; i < 750; i++) {
        WSmouse(&mx, &my, &down);
        if (down && !was) {
            LOG("down %g %g tick %d\n", mx, my, i);
            if (mx >= x && mx < x + w && my >= y + h - 23 && my < y + h) {
                if (i - last <= 12) { LOG("double-click in title\n"); if (shaded) doUnshade(); else doShade(); last = -100; }
                else last = i;
            }
        }
        was = down;
        usleep(40000);
    }
    LOG("end\n");
    return 0;
}
