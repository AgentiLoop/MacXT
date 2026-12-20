/* Window Shade for NeXTSTEP 3.3 and OPENSTEP 4.2 (68k) under MacXT.
 * Copyright (c) 2026 Todd Bruss, AgentiLoop.ai. MIT License; see LICENSE.txt.
 * Written from scratch on macOS; designed to work with the MacXT emulator only.
 * Build using the command in ReadMe.txt.
 *
 * Double-click a window's title bar and it rolls up into the title bar; double-click the
 * rolled-up title bar to roll it down. The window server lets one application order
 * another's windows in and out and read their pixels, but not resize them, so a shaded
 * window is ordered out and a window of ours showing a copy of its title bar takes its
 * place. Clicks in other applications' windows are not sent to us: the mouse is polled.
 * Rolling up and down plays a short swish (ShadeUp.snd, ShadeDown.snd, made by MakeSound.py). */
#import <appkit/appkit.h>
#import <soundkit/soundkit.h>
#import <dpsclient/wraps.h>
#import <sys/time.h>
#import <libc.h>
#import "WindowShadeWraps.h"

#define TITLE_BAR_HEIGHT 23              /* a titled window's title bar, its borders included */
#define TALLEST_TITLE_BAR 30             /* how far down a title bar's bottom line is looked for */
#ifndef NX_DOCKLEVEL
#define NX_DOCKLEVEL 5
#endif
#define MAXIMUM_SHADED_WINDOWS 32
#define MOUSE_POLL_SECONDS 0.04
#define DOUBLE_CLICK_MILLISECONDS 500    /* the most time between the two clicks */
#define POLLS_BETWEEN_SHADE_CHECKS 25    /* shaded windows are looked after once a second */

@interface TitleBarPictureView : View
{
    id titleBarPicture;
}
- initFrame:(const NXRect *)viewFrame titleBarPicture:picture;
@end

typedef struct {
    int shadedWindowNumber;              /* the window rolled up (global number) */
    int shadedWindowOwnerContext;        /* its application */
    int shadeWindowNumber;               /* our window in its place (global number) */
    id shadeWindow;
} ShadedWindow;

@interface WindowShade : Object
{
    id instructionsWindow;
    int ownContext;                      /* ours, as the window server reports owners */
    ShadedWindow shadedWindows[MAXIMUM_SHADED_WINDOWS];
    int shadedWindowCount;
    BOOL mouseButtonWasDown;
    int firstClickWindowNumber, pollsSinceShadeCheck;
    float firstClickX, firstClickY;
    long firstClickMilliseconds;
    id rollUpSound, rollDownSound, soundMenuItem;
    BOOL soundIsOn;
}
- unshadeForShadeWindowNumber:(int)shadeWindowNumber;
- (BOOL)isShadeWindowLocalNumber:(int)localWindowNumber;
- (BOOL)isShadeWindowNumber:(int)windowNumber;
- unshadeAll:sender;
- pollMouse;
- toggleSound:sender;
@end

static long millisecondsNow(void)
{
    struct timeval now;
    gettimeofday(&now, 0);
    return now.tv_sec % 1000000 * 1000 + now.tv_usec / 1000;   /* fits in 32 bits */
}

/* Whether a row of the picture is black from end to end, leaving out edgePixels at each
 * end: the border lines above and below a title bar are black all the way, a menu's black
 * bar is black inside its light left edge. */
static BOOL isRowBlack(id picture, int row, int edgePixels)
{
    unsigned char *pixelBytes = (unsigned char *)[(NXBitmapImageRep *)picture data];
    int bitsPerSample = [picture bitsPerSample], samplesPerPixel = [picture samplesPerPixel];
    int colorSampleCount = [picture numColors], bitsPerPixel = [picture bitsPerPixel];
    int pixelsWide = [picture pixelsWide], bytesPerRow = [picture bytesPerRow];
    int sampleMask = (1 << bitsPerSample) - 1;
    int blackSampleValue = [picture colorSpace] == NX_OneIsBlackColorSpace ? sampleMask : 0;
    int pixelColumn, sampleIndex;
    /* One sample per pixel is the same planar or not; several planes are not read here. */
    if (([picture isPlanar] && samplesPerPixel > 1) || bitsPerSample > 8 || row >= [picture pixelsHigh]) return NO;
    for (pixelColumn = edgePixels; pixelColumn < pixelsWide - edgePixels; pixelColumn++)
        for (sampleIndex = 0; sampleIndex < colorSampleCount && sampleIndex < samplesPerPixel; sampleIndex++) {
            /* 12-bit pixels are stored in 16 bits: step by whole pixels. */
            int bitOffset = pixelColumn * bitsPerPixel + sampleIndex * bitsPerSample;
            int sampleValue = (pixelBytes[row * bytesPerRow + bitOffset / 8]
                               >> (8 - bitsPerSample - bitOffset % 8)) & sampleMask;
            if (sampleValue != blackSampleValue) return NO;
        }
    return YES;
}

/* The height of the bar at the top of the picture, or 0 if there is none. A window's title
 * bar starts with a black line; a menu's starts with light edge lines and then a black bar.
 * Both end with a black line followed by two rows that are not black (a menu has a gray
 * line between its black bar and its bottom line). The ends of each row are left out:
 * a menu's edges are light. */
static int measuredTitleBarHeight(id picture)
{
    int rowCount = [picture pixelsHigh], row;
    if (rowCount < 12 || (!isRowBlack(picture, 0, 2) && !isRowBlack(picture, 1, 2) && !isRowBlack(picture, 2, 2)))
        return 0;
    for (row = 8; row + 2 < rowCount; row++)
        if (isRowBlack(picture, row, 2) && !isRowBlack(picture, row + 1, 2) && !isRowBlack(picture, row + 2, 2))
            return row + 1;
    return 0;
}

/* Clicks on a shade are not given to AppKit: they would make Window Shade the active
 * application, show its menu over a rolled-up menu and, while it is hidden, unhide it.
 * Double-clicks on shades are found by polling the mouse, like those on other windows. */
@interface WindowShadeApplication : Application
@end

@implementation WindowShadeApplication
- sendEvent:(NXEvent *)event
{
    if ((event->type == NX_LMOUSEDOWN || event->type == NX_LMOUSEUP || event->type == NX_LMOUSEDRAGGED
         || event->type == NX_RMOUSEDOWN || event->type == NX_RMOUSEUP || event->type == NX_RMOUSEDRAGGED)
        && [[self delegate] isShadeWindowLocalNumber:event->window])
        return self;
    return [super sendEvent:event];
}
@end

@implementation TitleBarPictureView
- initFrame:(const NXRect *)viewFrame titleBarPicture:picture
{
    [super initFrame:viewFrame];
    titleBarPicture = picture;
    return self;
}
- drawSelf:(const NXRect *)rects :(int)rectCount
{
    [titleBarPicture draw];
    return self;
}
- free
{
    [titleBarPicture free];
    return [super free];
}
@end

@implementation WindowShade

/* A sound in the application's folder, or nil if it is missing. */
static id soundFromApplicationFolder(const char *soundName)
{
    char soundPath[MAXPATHLEN + 1];
    if (![[NXBundle mainBundle] getPath:soundPath forResource:soundName ofType:"snd"]) return nil;
    return [[Sound alloc] initFromSoundfile:soundPath];
}

- (void)playSound:sound
{
    if (!soundIsOn || !sound) return;
    [sound stop];
    [sound play];
}

- toggleSound:sender
{
    soundIsOn = !soundIsOn;
    [soundMenuItem setTitle:soundIsOn ? "Sound Off" : "Sound On"];
    [[NXApp mainMenu] display];
    return self;
}

static void pollTimedEntry(DPSTimedEntry entry, double now, void *windowShade)
{
    [(id)windowShade pollMouse];
}

- (int)indexOfShadedWindow:(int)windowNumber
{
    int index;
    for (index = 0; index < shadedWindowCount; index++)
        if (shadedWindows[index].shadedWindowNumber == windowNumber) return index;
    return -1;
}

- (BOOL)isOwnWindow:(int)windowNumber
{
    int index, ownerContext = -1;
    for (index = 0; index < shadedWindowCount; index++)
        if (shadedWindows[index].shadeWindowNumber == windowNumber) return YES;
    NX_DURING
        WSwindowOwner(windowNumber, &ownerContext);
    NX_HANDLER
        ownerContext = ownContext;
    NX_ENDHANDLER
    return ownerContext == ownContext;
}

/* Reads the top rows of another window as a picture, or nil. */
- readTopRows:(int)rowCount ofWindow:(int)windowNumber width:(float)windowWidth height:(float)windowHeight
      focusingOn:focusView
{
    NXRect topStrip;
    id picture = nil;
    [focusView lockFocus];
    NX_DURING
        WSreadFromWindow(windowNumber);
        NXSetRect(&topStrip, 0, windowHeight - rowCount, windowWidth, rowCount);
        picture = [[NXBitmapImageRep alloc] initData:NULL fromRect:&topStrip];
        WSstopReadingFromWindow();
        NXPing();
    NX_HANDLER
        picture = nil;
    NX_ENDHANDLER
    [focusView unlockFocus];
    return picture;
}

/* Rolls up any window with a black-edged bar at its top: titled windows, panels, floating
 * palettes and menus, whatever their level. clickY is where the double-click was. */
- shadeWindowNumber:(int)windowNumber clickedAtY:(float)clickY
{
    float windowX, windowY, windowWidth, windowHeight;
    int windowLevel = -1, windowOwner = -1, shadeGlobalNumber = 0, titleBarHeight, probeRows;
    NXRect shadeFrame;
    id shadeWindow, titleBarPicture;
    if (shadedWindowCount == MAXIMUM_SHADED_WINDOWS || [self indexOfShadedWindow:windowNumber] >= 0)
        return self;
    NX_DURING
        WSwindowLevel(windowNumber, &windowLevel);
        WSwindowOwner(windowNumber, &windowOwner);
        WSwindowBounds(windowNumber, &windowX, &windowY, &windowWidth, &windowHeight);
    NX_HANDLER
        windowLevel = -1;
    NX_ENDHANDLER
    /* The desktop lies below level 0; the dock's tiles have no title bar to roll up into. */
    if (windowLevel < 0 || windowLevel == NX_DOCKLEVEL || windowOwner == ownContext
        || windowWidth < 40 || windowHeight < 12) return self;

    NXSetRect(&shadeFrame, windowX, windowY + windowHeight - TITLE_BAR_HEIGHT, windowWidth, TITLE_BAR_HEIGHT);
    shadeWindow = [[Window alloc] initContent:&shadeFrame style:NX_PLAINSTYLE backing:NX_BUFFERED
                                   buttonMask:0 defer:NO];
    [shadeWindow setDynamicDepthLimit:YES];
    probeRows = windowHeight < TALLEST_TITLE_BAR ? (int)windowHeight : TALLEST_TITLE_BAR;
    titleBarPicture = [self readTopRows:probeRows ofWindow:windowNumber width:windowWidth
                                 height:windowHeight focusingOn:[shadeWindow contentView]];
    titleBarHeight = titleBarPicture ? measuredTitleBarHeight(titleBarPicture) : 0;
    [titleBarPicture free];
    /* Only a double-click inside the bar counts. */
    if (titleBarHeight == 0 || clickY < windowY + windowHeight - titleBarHeight) {
        [shadeWindow free];
        return self;
    }
    titleBarPicture = [self readTopRows:titleBarHeight ofWindow:windowNumber width:windowWidth
                                 height:windowHeight focusingOn:[shadeWindow contentView]];
    if (!titleBarPicture) {
        [shadeWindow free];
        return self;
    }
    NXSetRect(&shadeFrame, windowX, windowY + windowHeight - titleBarHeight, windowWidth, titleBarHeight);
    [shadeWindow placeWindow:&shadeFrame];
    NXSetRect(&shadeFrame, 0, 0, windowWidth, titleBarHeight);
    [[shadeWindow setContentView:[[TitleBarPictureView alloc] initFrame:&shadeFrame
                                                       titleBarPicture:titleBarPicture]] free];
    [shadeWindow display];
    NXConvertWinNumToGlobal([shadeWindow windowNum], (unsigned int *)&shadeGlobalNumber);
    NX_DURING
        if (windowLevel != NX_NORMALLEVEL) WSsetWindowLevel(windowLevel, shadeGlobalNumber);
        NXPing();
    NX_HANDLER
    NX_ENDHANDLER
    /* AppKit orders the shade in, so that it sends us the shade's clicks; while we are
     * hidden that would unhide us, so then the window server is told directly. */
    if (![NXApp isHidden]) [shadeWindow orderFront:self];
    NX_DURING
        if ([NXApp isHidden]) WSorderWindow(NX_ABOVE, 0, shadeGlobalNumber);
        WSorderWindow(NX_OUT, 0, windowNumber);
        NXPing();
    NX_HANDLER
        shadeGlobalNumber = 0;
    NX_ENDHANDLER
    if (!shadeGlobalNumber) {
        [shadeWindow orderOut:self];
        [shadeWindow free];
        return self;
    }
    shadedWindows[shadedWindowCount].shadedWindowNumber = windowNumber;
    shadedWindows[shadedWindowCount].shadedWindowOwnerContext = windowOwner;
    shadedWindows[shadedWindowCount].shadeWindowNumber = shadeGlobalNumber;
    shadedWindows[shadedWindowCount].shadeWindow = shadeWindow;
    shadedWindowCount++;
    [self playSound:rollUpSound];
    return self;
}

/* Puts the window back in place of its shade (or only drops the shade if the window has
 * gone) and forgets it. */
- (void)unshadeEntryAtIndex:(int)index restoringWindow:(BOOL)restoringWindow
{
    ShadedWindow entry = shadedWindows[index];
    BOOL shadeIsOnScreen = NO;
    NX_DURING
        if (restoringWindow) {
            /* In the shade's place, or in front if the shade is out (we were hidden). */
            WSisWindowOnScreen(entry.shadeWindowNumber, &shadeIsOnScreen);
            WSorderWindow(NX_ABOVE, shadeIsOnScreen ? entry.shadeWindowNumber : 0, entry.shadedWindowNumber);
        }
        NXPing();
    NX_HANDLER
    NX_ENDHANDLER
    [entry.shadeWindow orderOut:self];
    [entry.shadeWindow free];
    shadedWindows[index] = shadedWindows[--shadedWindowCount];
    if (restoringWindow) [self playSound:rollDownSound];
}

- unshadeForShadeWindowNumber:(int)shadeWindowNumber
{
    int index, ownerContext;
    for (index = 0; index < shadedWindowCount; index++)
        if (shadedWindows[index].shadeWindowNumber == shadeWindowNumber) {
            ownerContext = shadedWindows[index].shadedWindowOwnerContext;
            [self unshadeEntryAtIndex:index restoringWindow:YES];
            /* The window rolled down belongs to the active application now. */
            [NXApp activate:ownerContext];
            break;
        }
    return self;
}

- (BOOL)isShadeWindowNumber:(int)windowNumber
{
    int index;
    for (index = 0; index < shadedWindowCount; index++)
        if (shadedWindows[index].shadeWindowNumber == windowNumber) return YES;
    return NO;
}

- (BOOL)isShadeWindowLocalNumber:(int)localWindowNumber
{
    int index;
    for (index = 0; index < shadedWindowCount; index++)
        if ([shadedWindows[index].shadeWindow windowNum] == localWindowNumber) return YES;
    return NO;
}

- unshadeAll:sender
{
    while (shadedWindowCount) [self unshadeEntryAtIndex:shadedWindowCount - 1 restoringWindow:YES];
    return self;
}

/* A shaded window that its application closed, or ordered back in by itself, needs its
 * shade no more. */
- (void)dropShadesNoLongerNeeded
{
    int index;
    for (index = shadedWindowCount - 1; index >= 0; index--) {
        BOOL isOnScreen = NO, isGone = NO;
        float windowX, windowY, windowWidth, windowHeight;
        NX_DURING
            WSwindowBounds(shadedWindows[index].shadedWindowNumber, &windowX, &windowY, &windowWidth, &windowHeight);
            WSisWindowOnScreen(shadedWindows[index].shadedWindowNumber, &isOnScreen);
        NX_HANDLER
            isGone = YES;
        NX_ENDHANDLER
        if (isGone || isOnScreen) [self unshadeEntryAtIndex:index restoringWindow:NO];
    }
}

- (void)mousePressedAtX:(float)mouseX y:(float)mouseY
{
    float windowX, windowY, windowWidth, windowHeight;
    int pressedWindow = -1;
    BOOL pressedShade;
    long now = millisecondsNow();
    NX_DURING
        WSfrontWindowAtPoint(mouseX, mouseY, &pressedWindow);
        if (pressedWindow >= 0) WSwindowBounds(pressedWindow, &windowX, &windowY, &windowWidth, &windowHeight);
    NX_HANDLER
        pressedWindow = -1;
    NX_ENDHANDLER
    /* A shade, or another application's title bar; our other windows get their clicks
     * as events. */
    pressedShade = pressedWindow >= 0 && [self isShadeWindowNumber:pressedWindow];
    if (pressedWindow < 0 || (!pressedShade && (mouseY < windowY + windowHeight - TALLEST_TITLE_BAR
                                                || [self isOwnWindow:pressedWindow]))) {
        firstClickWindowNumber = -1;
        return;
    }
    if (pressedWindow == firstClickWindowNumber && now - firstClickMilliseconds <= DOUBLE_CLICK_MILLISECONDS
        && mouseX - firstClickX <= 6 && firstClickX - mouseX <= 6
        && mouseY - firstClickY <= 6 && firstClickY - mouseY <= 6) {
        firstClickWindowNumber = -1;
        if (pressedShade) [self unshadeForShadeWindowNumber:pressedWindow];
        else [self shadeWindowNumber:pressedWindow clickedAtY:mouseY];
        return;
    }
    firstClickWindowNumber = pressedWindow;
    firstClickMilliseconds = now;
    firstClickX = mouseX;
    firstClickY = mouseY;
}

- pollMouse
{
    float mouseX, mouseY;
    int buttonIsDown = 0;
    NX_DURING
        WSmouseLocationAndButton(&mouseX, &mouseY, &buttonIsDown);
    NX_HANDLER
        buttonIsDown = mouseButtonWasDown;
    NX_ENDHANDLER
    if (buttonIsDown && !mouseButtonWasDown) [self mousePressedAtX:mouseX y:mouseY];
    mouseButtonWasDown = buttonIsDown;
    if (shadedWindowCount && ++pollsSinceShadeCheck >= POLLS_BETWEEN_SHADE_CHECKS) {
        pollsSinceShadeCheck = 0;
        [self dropShadesNoLongerNeeded];
    }
    return self;
}

- appDidInit:sender
{
    NXRect instructionsFrame = {{100, 600}, {340, 96}}, instructionsTextFrame = {{12, 8}, {316, 80}};
    id menu, instructionsText;
    int instructionsGlobalNumber = 0;
    menu = [[Menu alloc] initTitle:"Window Shade"];
    [[menu addItem:"Info..." action:@selector(about:) keyEquivalent:0] setTarget:self];
    [[menu addItem:"Unshade All" action:@selector(unshadeAll:) keyEquivalent:'u'] setTarget:self];
    soundMenuItem = [menu addItem:"Sound Off" action:@selector(toggleSound:) keyEquivalent:0];
    [soundMenuItem setTarget:self];
    [[menu addItem:"Hide" action:@selector(hide:) keyEquivalent:'h'] setTarget:NXApp];
    [[menu addItem:"Quit" action:@selector(terminate:) keyEquivalent:'q'] setTarget:NXApp];
    [menu sizeToFit]; [NXApp setMainMenu:menu];
    /* Clicking a shade makes us the active application and shows our main menu: at the
     * top right it stays clear of the other applications' menus, which sit at the top left,
     * so it never covers a rolled-up menu. */
    {
        NXRect menuFrame;
        NXSize screenSize;
        [NXApp getScreenSize:&screenSize];
        [menu getFrame:&menuFrame];
        [menu moveTopLeftTo:screenSize.width - menuFrame.size.width :screenSize.height];
    }
    instructionsWindow = [[Window alloc] initContent:&instructionsFrame style:NX_TITLEDSTYLE
                                             backing:NX_BUFFERED buttonMask:NX_MINIATURIZEBUTTONMASK defer:NO];
    [instructionsWindow setTitle:"Window Shade"];
    instructionsText = [[TextField alloc] initFrame:&instructionsTextFrame];
    [instructionsText setEditable:NO]; [instructionsText setSelectable:NO]; [instructionsText setBezeled:NO];
    [instructionsText setBackgroundGray:NX_LTGRAY];
    [[instructionsText cell] setWrap:YES];
    [instructionsText setStringValue:"Double-click the title bar of any window to roll it up. "
        "Double-click the rolled-up title bar to roll it down again. "
        "Window Shade keeps working while hidden; quitting it rolls every window down."];
    [[instructionsWindow contentView] addSubview:instructionsText];
    [instructionsWindow display]; [instructionsWindow makeKeyAndOrderFront:self];
    NXConvertWinNumToGlobal([instructionsWindow windowNum], (unsigned int *)&instructionsGlobalNumber);
    WSwindowOwner(instructionsGlobalNumber, &ownContext);
    firstClickWindowNumber = -1;
    rollUpSound = soundFromApplicationFolder("ShadeUp");
    rollDownSound = soundFromApplicationFolder("ShadeDown");
    soundIsOn = YES;
    DPSAddTimedEntry(MOUSE_POLL_SECONDS, pollTimedEntry, self, NX_BASETHRESHOLD);
    return self;
}

/* Hiding the application orders all its windows out, shades included: the shades are put
 * back with the window server, so that rolled-up windows stay rolled up and Window Shade
 * keeps working while hidden. */
- appDidHide:sender
{
    int index;
    NX_DURING
        for (index = 0; index < shadedWindowCount; index++)
            WSorderWindow(NX_ABOVE, 0, shadedWindows[index].shadeWindowNumber);
        NXPing();
    NX_HANDLER
    NX_ENDHANDLER
    return self;
}

- appWillTerminate:sender
{
    [self unshadeAll:self];
    return self;
}

- about:sender
{
    NXRunAlertPanel("About Window Shade",
        "Window Shade by Todd Bruss. Copyright (c) 2026 AgentiLoop.ai. MIT License. "
        "Written from scratch on macOS for NeXTSTEP 3.3 and OPENSTEP 4.2 (68k), for the MacXT emulator only.",
        "OK", 0, 0);
    return self;
}
@end

int main(int argc, char *argv[])
{
    NXApp = [WindowShadeApplication new];
    [NXApp setDelegate:[[WindowShade alloc] init]];
    [NXApp run];
    [NXApp free];
    return 0;
}
