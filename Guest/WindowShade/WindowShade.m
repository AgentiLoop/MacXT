/* WindowShade for NeXTSTEP 3.3 and OPENSTEP 4.2 (68k) under MacXT.
 * Copyright (c) 2026 Todd Bruss, AgentiLoop.ai. MIT License; see LICENSE.txt.
 * Written from scratch on macOS. Build using the command in ReadMe.txt.
 *
 * Double-click a window's title bar and the window rolls up into its title bar; double-click
 * that bar to roll it down again. The bar can be dragged; the window comes back where the bar
 * is. The bar is WindowShade's own window, showing a picture of the title bar read from the
 * screen; the window itself is only ordered out, so its application never notices. */
#import <appkit/appkit.h>
#import <libc.h>
#import <stdarg.h>
#import <math.h>
#import "wswraps.h"

#define TITLE 23            /* height of a NeXTSTEP title bar, border included */
#define MAXSHADES 64
#define DOUBLE_CLICK 0.5    /* seconds between the two presses */

typedef struct { int target; float height; id bar; int barGlobal; } Shade;
static Shade shades[MAXSHADES];
static int count;
static BOOL verbose;

static void say(const char *format, ...)
{
    va_list args;
    if (!verbose) return;
    va_start(args, format); vfprintf(stderr, format, args); va_end(args);
}

static int globalNumber(id window)
{
    unsigned int global = 0;
    NXConvertWinNumToGlobal([window windowNum], &global);
    return (int)global;
}

/* Whether the window still exists, with its bounds. A window whose application quit is gone. */
static volatile BOOL found;
static BOOL boundsOf(int win, float *x, float *y, float *w, float *h)
{
    found = NO;
    NX_DURING
        WSbounds(win, x, y, w, h); NXPing(); found = YES;
    NX_HANDLER
    NX_ENDHANDLER
    return found;
}

static void forget(int i)
{
    [shades[i].bar orderOut:nil];
    [shades[i].bar free];
    shades[i] = shades[--count];
}

static void rollDown(int i)
{
    NXRect frame;
    int target = shades[i].target;
    [shades[i].bar getFrame:&frame];
    NX_DURING
        WSmove(frame.origin.x, frame.origin.y + TITLE - shades[i].height, target);
        WSorder(NX_ABOVE, shades[i].barGlobal, target);
        NXPing();
    NX_HANDLER
        say("roll down %d failed\n", target);
    NX_ENDHANDLER
    forget(i);
    say("rolled down %d\n", target);
}

/* The title bar's pixels as they are on screen: a nonretained window that does not paint
 * itself, put over the title bar, reads what lies under it. */
static id titlePicture(float x, float y, float w)
{
    NXRect r;
    id grab, picture;
    NXSetRect(&r, x, y, w, TITLE);
    grab = [[Window alloc] initContent:&r style:NX_PLAINSTYLE backing:NX_NONRETAINED buttonMask:0 defer:NO];
    PSsetautofill(NO, [grab windowNum]);
    [grab orderFront:nil];
    NXSetRect(&r, 0, 0, w, TITLE);
    [[grab contentView] lockFocus];
    picture = [[NXBitmapImageRep alloc] initData:NULL fromRect:&r];
    [[grab contentView] unlockFocus];
    [grab orderOut:nil];
    [grab free];
    return picture;
}

@interface ShadeBar : View
@end

@implementation ShadeBar
- (BOOL)acceptsFirstMouse:(NXEvent *)event { return YES; }

/* A double-click rolls the window down; a drag moves the bar. */
- mouseDown:(NXEvent *)event
{
    NXPoint start = event->location, now;
    NXRect frame;
    NXEvent *next;
    int i, mask;
    if (event->data.mouse.click >= 2) {
        for (i = 0; i < count; i++) if (shades[i].bar == window) { rollDown(i); break; }
        return self;
    }
    [window getFrame:&frame];
    [window convertBaseToScreen:&start];
    mask = [window addToEventMask:NX_MOUSEDRAGGEDMASK];
    while ((next = [NXApp getNextEvent:NX_MOUSEUPMASK | NX_MOUSEDRAGGEDMASK])->type != NX_MOUSEUP) {
        now = next->location;
        [window convertBaseToScreen:&now];
        [window moveTo:frame.origin.x + now.x - start.x :frame.origin.y + now.y - start.y];
    }
    [window setEventMask:mask];
    return self;
}
@end

static void rollUp(int target, float x, float y, float w, float h)
{
    NXRect r;
    id picture, bar;
    if (count == MAXSHADES) return;
    picture = titlePicture(x, y + h - TITLE, w);
    NXSetRect(&r, x, y + h - TITLE, w, TITLE);
    bar = [[Window alloc] initContent:&r style:NX_PLAINSTYLE backing:NX_BUFFERED buttonMask:0 defer:NO];
    [bar setContentView:[[ShadeBar alloc] init]];
    [[bar contentView] lockFocus];
    if (picture) [picture draw];
    [[bar contentView] unlockFocus];
    [picture free];
    shades[count].target = target;
    shades[count].height = h;
    shades[count].bar = bar;
    shades[count].barGlobal = globalNumber(bar);
    NX_DURING
        WSorder(NX_ABOVE, target, shades[count].barGlobal);
        [bar flushWindow];
        WSorder(NX_OUT, 0, target);
        NXPing();
        count++;
        say("rolled up %d (%g %g %g %g)\n", target, x, y, w, h);
    NX_HANDLER
        say("roll up %d failed\n", target);
        [bar free];
    NX_ENDHANDLER
}

static int isOurs(int win)
{
    int i;
    for (i = 0; i < count; i++) if (shades[i].barGlobal == win) return 1;
    return 0;
}

/* Double-clicks anywhere on screen, watched from here: the title bar belongs to another
 * application, which gets the clicks as usual. */
static void watch(DPSTimedEntry entry, double now, void *data)
{
    static BOOL wasDown;
    static double lastPress = -10, lastCheck;
    static float lastX, lastY;
    float mx, my, x, y, w, h;
    int down = 0, win = 0, level = 0, i;
    WSmouse(&mx, &my, &down);
    if (down && !wasDown) {
        if (now - lastPress < DOUBLE_CLICK && fabs(mx - lastX) < 4 && fabs(my - lastY) < 4) {
            lastPress = -10;
            WSunder(mx, my, &win, &level, &x, &y, &w, &h);
            say("double-click %g %g: window %d level %d (%g %g %g %g)\n", mx, my, win, level, x, y, w, h);
            if (level == 0 && !isOurs(win) && h > TITLE + 4 && my >= y + h - TITLE)
                rollUp(win, x, y, w, h);
        } else {
            lastPress = now; lastX = mx; lastY = my;
        }
    }
    wasDown = down;
    /* A rolled-up window whose application quit leaves its bar behind: remove it. */
    if (now - lastCheck > 2) {
        lastCheck = now;
        for (i = count - 1; i >= 0; i--)
            if (!boundsOf(shades[i].target, &x, &y, &w, &h)) { say("window %d gone\n", shades[i].target); forget(i); }
    }
}

@interface Controller : Object
@end

@implementation Controller
- about:sender
{
    NXRunAlertPanel("About WindowShade",
        "Double-click a window's title bar to roll the window up into it, and double-click "
        "the bar to roll it down. Drag the bar to move it. Quitting WindowShade rolls every "
        "window down.\n\nby Todd Bruss. Copyright (c) 2026 AgentiLoop.ai. MIT License.",
        "OK", 0, 0);
    return self;
}

- appDidInit:sender
{
    id menu = [[Menu alloc] initTitle:"WindowShade"];
    [[menu addItem:"Info..." action:@selector(about:) keyEquivalent:0] setTarget:self];
    [[menu addItem:"Hide" action:@selector(hide:) keyEquivalent:'h'] setTarget:NXApp];
    [[menu addItem:"Quit" action:@selector(terminate:) keyEquivalent:'q'] setTarget:NXApp];
    [menu sizeToFit];
    [NXApp setMainMenu:menu];
    DPSAddTimedEntry(0.04, watch, NULL, NX_BASETHRESHOLD);
    return self;
}

- appWillTerminate:sender
{
    while (count > 0) rollDown(count - 1);
    return self;
}
@end

int main(int argc, char *argv[])
{
    verbose = argc > 1 && !strcmp(argv[1], "-v");
#ifdef TEST
    verbose = YES; freopen("/ws/exp.log", "w", stderr);
#endif
    if (verbose) setbuf(stderr, 0);
    NXApp = [Application new];
    [NXApp setDelegate:[[Controller alloc] init]];
    [NXApp run];
    [NXApp free];
    return 0;
}
