/*
 * WebBrowser for NeXTSTEP 3.3 and OPENSTEP 4.2 (68k) under MacXT.
 * Copyright (c) 2026 Todd Bruss, AgentiLoop.ai. MIT License; see LICENSE.txt.
 * Written from scratch on macOS; designed to work with the MacXT emulator only.
 *
 * The page is rendered by WebKit on the Mac (MacXT's WebBrowserHost.swift) and shown
 * here; the mouse and the keys go back to it. The two talk over a TCP connection to
 * port 3333 of the host "mac" (10.7.4.1, the gateway of MacXT's network). The messages
 * are listed in WebBrowserHost.swift.
 *
 * With Live Page on, MacXT puts WebKit's own view over the page in this window, on the
 * Mac's screen. The Mac is told where the page is and which windows are in front of it;
 * the window server knows, and is asked many times a second.
 *
 * Build, with the NEXTSTEP 3.3 Developer tools (the Workspace starts only programs
 * that have an icon in their __ICON segment):
 *     pswrap -a -h WebBrowserWraps.h -o WebBrowserWraps.c WebBrowserWraps.psw
 *     cc -O -Wall -sectcreate __ICON __header WebBrowser.iconheader \
 *        -sectcreate __ICON app WebBrowser.tiff -segprot __ICON r r \
 *        -o WebBrowser.app/WebBrowser WebBrowser.m WebBrowserWraps.c -lNeXT_s -lsys_s
 *     strip WebBrowser.app/WebBrowser
 */

#import <appkit/appkit.h>
#import <dpsclient/wraps.h>
#import <sys/types.h>
#import <sys/socket.h>
#import <sys/stat.h>
#import <sys/file.h>
#import <netinet/in.h>
#import <netinet/in_systm.h>
#import <netinet/tcp.h>
#import <netdb.h>
#import <libc.h>
#import <errno.h>
#import "WebBrowserWraps.h"

#define PORT 3333
#define TOOLBAR 30.0
#define STATUSBAR 20.0
#define TILE 32
#define LONGEST_PLACE (12 + 8 * 40)     /* a place message with the 40 covers a wrap answers */
#define PLACE_SECONDS 0.02              /* between looks at where the page is... */
#define RESTING_LOOKS 3                 /* ...and only every third while nothing moves */

@interface PageView : View
{
    id browser;
}
- initFrame:(const NXRect *)frameRect browser:aBrowser;
@end

@interface BrowserScroller : Scroller
{
    BOOL tracking;
}
- (BOOL)isTracking;
@end

@implementation BrowserScroller

- (BOOL)isTracking { return tracking; }

- mouseDown:(NXEvent *)event
{
    tracking = YES;
    [super mouseDown:event];
    tracking = NO;
    return self;
}

@end

@interface Browser : Object
{
    id window, pageView, addressField, statusField;
    id backButton, forwardButton, reloadButton, upButton, downButton, scroller;
    int sock;
    BOOL drawing;               /* a picture is arriving */
    BOOL stale;                 /* something beside the picture was drawn and is not flushed yet */
    BOOL color;
    BOOL deep;                  /* the screen has eight bits a component (NeXTdimension) */
    int depth;                  /* the format the Mac sends now: 2, 8, 12, 16 or 24 */
    int smoothing;              /* percent of the Mac's text smoothing kept, 0 none */
    int nextFonts;
    id nextFontItem, macFontItem;
    BOOL live;                  /* the Mac shows the page itself over this window */
    id liveItem;
    unsigned char place[LONGEST_PLACE];     /* the last place the Mac was told */
    int placeLength, looksAtRest;
    int pageWidth, pageHeight;
    unsigned char *input;
    int inputLength, inputCapacity;
    unsigned char *pixels;
    int pixelCapacity;
    unsigned char *expanded;    /* 8- and 16-bit pixels in a format NXDrawBitmap takes */
    int expandedCapacity;
    int file;                   /* a download being received, or -1 */
    unsigned long fileRemaining;
    char fileName[MAXPATHLEN];
    char title[512];
    BOOL loading;
}
- appDidInit:sender;
- (BOOL)isColor;
- sendBytes:(const unsigned char *)bytes length:(int)length;
- sendLetter:(char)letter;
- mouse:(int)kind at:(const NXPoint *)point clicks:(int)clicks;
- key:(int)down event:(NXEvent *)event;
- copyPage;
- copied:(const char *)text length:(int)length;
- readSocket;
- finishDownload;
- layout;
- about:sender;
- smooth:sender;
- sendSmoothing;
- fonts:sender;
- sendFonts;
- colors:sender;
- live:sender;
- tellPlace;
@end

static void word(unsigned char *p, int value)
{
    p[0] = (value >> 8) & 0xFF;
    p[1] = value & 0xFF;
}

static long long32(const unsigned char *p)
{
    return ((long)p[0] << 24) | ((long)p[1] << 16) | ((long)p[2] << 8) | p[3];
}
/* Native drawing pixels, prepared once rather than scaled for every rectangle.
 * The 68k is big-endian, so word stores have NXDrawBitmap's component order. */
static unsigned short colors256Short[256];
static unsigned int colors256Long[256], reds565[32], greens565[64], blues565[32];

static void prepareColors(void)
{
    static int ready;
    int p;

    if (ready) return;
    for (p = 0; p < 256; p++) {
        int r = (p >> 5) * 255 / 7;
        int g = ((p >> 2) & 7) * 255 / 7;
        int b = (p & 3) * 255 / 3;

        colors256Short[p] = ((r + 8) / 17) << 12 | ((g + 8) / 17) << 8 | ((b + 8) / 17) << 4 | 15;
        colors256Long[p] = (unsigned int)r << 24 | g << 16 | b << 8 | 255;
    }
    for (p = 0; p < 32; p++) {
        reds565[p] = (unsigned int)(p * 255 / 31) << 24;
        blues565[p] = (p * 255 / 31) << 8 | 255;
    }
    for (p = 0; p < 64; p++) greens565[p] = (p * 255 / 63) << 16;
    ready = 1;
}

static void expandColors(const unsigned char *in, unsigned char *buffer, int count, int depth, int deep)
{
    prepareColors();
    if (depth == 8 && !deep) {
        unsigned short *out = (unsigned short *)buffer;

        while (count-- > 0) *out++ = colors256Short[*in++];
    } else if (depth == 8) {
        unsigned int *out = (unsigned int *)buffer;

        while (count-- > 0) *out++ = colors256Long[*in++];
    } else {
        unsigned int *out = (unsigned int *)buffer;

        while (count-- > 0) {
            int p = in[0] << 8 | in[1];

            in += 2;
            *out++ = reds565[p >> 11] | greens565[(p >> 5) & 63] | blues565[p & 31];
        }
    }
}



@implementation PageView

- initFrame:(const NXRect *)frameRect browser:aBrowser
{
    [super initFrame:frameRect];
    browser = aBrowser;
    [self setOpaque:YES];
    return self;
}

- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)acceptsFirstMouse { return YES; }

/* The page is drawn as it arrives; this only clears what has no picture yet. */
- drawSelf:(const NXRect *)rects :(int)count
{
    PSsetgray(NX_WHITE);
    NXRectFill(&bounds);
    return self;
}

- mouseDown:(NXEvent *)event
{
    NXPoint p = event->location;
    int oldMask, done = 0;
    NXEvent *next;

    [window makeFirstResponder:self];
    [self convertPoint:&p fromView:nil];
    [browser mouse:1 at:&p clicks:event->data.mouse.click];
    oldMask = [window addToEventMask:NX_LMOUSEDRAGGEDMASK];
    while (!done) {
        next = [NXApp getNextEvent:NX_LMOUSEUPMASK | NX_LMOUSEDRAGGEDMASK];
        p = next->location;
        [self convertPoint:&p fromView:nil];
        if (next->type == NX_LMOUSEUP) {
            [browser mouse:2 at:&p clicks:next->data.mouse.click];
            done = 1;
        } else {
            [browser mouse:3 at:&p clicks:1];
        }
    }
    [window setEventMask:oldMask];
    return self;
}

- mouseMoved:(NXEvent *)event
{
    NXPoint p = event->location;

    [self convertPoint:&p fromView:nil];
    if (NXPointInRect(&p, &bounds)) [browser mouse:0 at:&p clicks:0];
    return self;
}

- keyDown:(NXEvent *)event { [browser key:1 event:event]; return self; }
- keyUp:(NXEvent *)event { [browser key:0 event:event]; return self; }
- copy:sender { [browser copyPage]; return self; }

@end

static void socketReady(int fd, void *userData)
{
    [(id)userData readSocket];
}

static void lookAtPlace(DPSTimedEntry entry, double now, void *userData)
{
    [(id)userData tellPlace];
}

@implementation Browser

- (BOOL)isColor { return color; }

- status:(const char *)text
{
    [statusField setStringValue:text];
    stale = YES;
    return self;
}

- sendBytes:(const unsigned char *)bytes length:(int)length
{
    int done = 0, count;

    if (sock < 0) return self;
    while (done < length) {
        count = write(sock, bytes + done, length - done);
        if (count <= 0) {
            if (count < 0 && errno == EINTR) continue;
            break;
        }
        done += count;
    }
    return self;
}

- sendLetter:(char)letter
{
    unsigned char c = letter;
    return [self sendBytes:&c length:1];
}

- sendSize:(char)letter
{
    unsigned char m[6];

    m[0] = letter;
    word(m + 1, pageWidth);
    word(m + 3, pageHeight);
    m[5] = depth;
    return [self sendBytes:m length:letter == 'H' ? 6 : 5];
}

- mouse:(int)kind at:(const NXPoint *)point clicks:(int)clicks
{
    unsigned char m[7];
    int x = point->x, y = pageHeight - point->y;

    if (x < 0) x = 0;
    if (y < 0) y = 0;
    if (x >= pageWidth) x = pageWidth - 1;
    if (y >= pageHeight) y = pageHeight - 1;
    m[0] = 'M';
    m[1] = kind;
    word(m + 2, x);
    word(m + 4, y);
    m[6] = clicks;
    return [self sendBytes:m length:7];
}

- key:(int)down event:(NXEvent *)event
{
    unsigned char m[7];
    int flags = 0;

    if (event->flags & NX_SHIFTMASK) flags |= 1;
    if (event->flags & NX_CONTROLMASK) flags |= 2;
    if (event->flags & NX_ALTERNATEMASK) flags |= 4;
    if (event->flags & NX_COMMANDMASK) flags |= 8;
    m[0] = 'K';
    m[1] = down;
    m[2] = event->data.key.charSet == NX_SYMBOLSET ? 1 : 0;
    word(m + 3, event->data.key.charCode);
    word(m + 5, flags);
    return [self sendBytes:m length:7];
}

/* Edit > Copy: the Mac answers with what is selected in the page. */
- copyPage
{
    static const unsigned char press[7] = {'K', 1, 0, 0, 'c', 0, 8};

    return [self sendBytes:press length:7];
}

/* A text the page copied, by this or by a button of its own. */
- copied:(const char *)text length:(int)length
{
    id pasteboard = [Pasteboard new];

    [pasteboard declareTypes:&NXAsciiPboardType num:1 owner:nil];
    if ([pasteboard writeType:NXAsciiPboardType data:text length:length]) [self status:"Copied."];
    else [self status:"Could not copy."];
    return self;
}

/* The page scrolled by lines (kind 0) or pages (1), or to a place (2: 65535ths of the way down). */
- scrollKind:(int)kind value:(int)value
{
    unsigned char m[4];

    m[0] = 'V';
    m[1] = kind;
    word(m + 2, value);
    return [self sendBytes:m length:4];
}

/* The scroller's action. */
- scroll:sender
{
    switch ([sender hitPart]) {
    case NX_DECLINE: return [self scrollKind:0 value:-1];
    case NX_INCLINE: return [self scrollKind:0 value:1];
    case NX_DECPAGE: return [self scrollKind:1 value:-1];
    case NX_INCPAGE: return [self scrollKind:1 value:1];
    case NX_KNOB: case NX_JUMP: return [self scrollKind:2 value:(int)([sender floatValue] * 65535)];
    }
    return self;
}

/* Actions of the buttons and the address field. */
- about:sender
{
    NXRunAlertPanel("About WebBrowser",
        "WebBrowser by Todd Bruss. Copyright (c) 2026 AgentiLoop.ai. MIT License. "
        "Written from scratch on macOS for NeXTSTEP 3.3 and OPENSTEP 4.2 (68k), for the MacXT emulator only. "
        "Pages are rendered on the Mac by WebKit.",
        "OK", NULL, NULL);
    return self;
}

/* Text Smoothing: an item's tag is the percent of it kept, 0 for Off. */
- sendSmoothing
{
    unsigned char m[2];

    m[0] = 'T';
    m[1] = smoothing;
    return sock < 0 ? self : [self sendBytes:m length:2];
}

- smooth:sender
{
    smoothing = [[sender selectedCell] tag];
    [self status:smoothing == 100 ? "Text Smoothing 100%" : smoothing == 75 ? "Text Smoothing 75%"
                : smoothing == 50 ? "Text Smoothing 50%" : smoothing == 25 ? "Text Smoothing 25%" : "Text Smoothing off"];
    return [self sendSmoothing];
}

- sendFonts
{
    unsigned char m[2];

    m[0] = 'N';
    m[1] = nextFonts;
    return [self sendBytes:m length:2];
}

- fonts:sender
{
    nextFonts = [[sender selectedCell] tag];
    [nextFontItem setState:nextFonts];
    [macFontItem setState:!nextFonts];
    return [self sendFonts];
}

/* Color: an item's tag is the format's bits a pixel. The change takes effect at "b",
 * once any picture already sent in the old format has been drawn. */
- colors:sender
{
    unsigned char m[2];
    int wanted = [[sender selectedCell] tag];

    if (sock < 0 || wanted == depth) return self;
    m[0] = 'D';
    m[1] = wanted;
    [self sendBytes:m length:2];
    return [self status:wanted == 8 ? "Changing to 256 colors..." : wanted == 12 ? "Changing to 4096 colors..."
                      : wanted == 16 ? "Changing to thousands of colors..." : "Changing to millions of colors..."];
}

/* Live Page: on, the Mac shows the page itself, as long as it is to look as on the Mac; with
 * NeXT's fonts, less Text Smoothing or fewer Colors, or off, its pictures are drawn here. */
- live:sender
{
    live = !live;
    [liveItem setState:live];
    if (live && (nextFonts || smoothing != 100 || depth != (deep ? 24 : 12)))
        [self status:"Live Page shows with Mac fonts, 100% Text Smoothing and the most Colors."];
    return [self tellPlace];
}

/* Tells the Mac where the page is on the screen, if that has changed: 'L', whether to show
 * it there, whether the screen is deep, the screen's size, the page's top left corner on it,
 * and the parts of the page that other windows are in front of, from its own top left. */
- tellPlace
{
    unsigned char m[LONGEST_PLACE];
    float x, y, covers[160];
    int onScreen = 0, count = 0, i, n = 12, number;
    const NXScreen *screen = [window screen];
    NXRect page, cover;

    if (sock < 0 || (looksAtRest > 50 && looksAtRest % RESTING_LOOKS && looksAtRest++)) return self;
    bzero((char *)m, sizeof m);
    m[0] = 'L';
    if (live && screen) {
        NX_DURING
            NXConvertWinNumToGlobal([window windowNum], (unsigned int *)&number);
            WBwindowPlace(number, 40, &x, &y, &onScreen, &count, covers);
        NX_HANDLER
            onScreen = 0;
        NX_ENDHANDLER
    }
    if (onScreen) {
        [pageView getBounds:&page];
        [pageView convertRect:&page toView:nil];
        page.origin.x += x;
        page.origin.y += y;
        m[1] = 1;
        m[2] = deep;
        word(m + 3, (int)screen->screenBounds.size.width);
        word(m + 5, (int)screen->screenBounds.size.height);
        word(m + 7, (int)(page.origin.x - screen->screenBounds.origin.x));
        word(m + 9, (int)(screen->screenBounds.origin.y + screen->screenBounds.size.height
                          - page.origin.y - page.size.height));
        for (i = 0; i < count; i++) {
            NXSetRect(&cover, covers[4 * i], covers[4 * i + 1], covers[4 * i + 2], covers[4 * i + 3]);
            if (!NXIntersectionRect(&page, &cover)) continue;
            word(m + n, (int)(cover.origin.x - page.origin.x));
            word(m + n + 2, (int)(page.origin.y + page.size.height - cover.origin.y - cover.size.height));
            word(m + n + 4, (int)cover.size.width);
            word(m + n + 6, (int)cover.size.height);
            n += 8;
            m[11]++;
        }
    }
    if (n == placeLength && bcmp(m, place, n) == 0) {
        looksAtRest++;
        return self;
    }
    bcopy(m, place, n);
    placeLength = n;
    looksAtRest = 0;
    return [self sendBytes:m length:n];
}

- back:sender { return [self sendLetter:'B']; }
- forward:sender { return [self sendLetter:'F']; }
- reload:sender { return [self sendLetter:loading ? 'X' : 'R']; }
- pageUp:sender { return [self scrollKind:1 value:-1]; }
- pageDown:sender { return [self scrollKind:1 value:1]; }

- go:sender
{
    const char *text = [addressField stringValue];
    int length = strlen(text);
    unsigned char *m;

    if (length == 0 || length > 2000) return self;
    m = (unsigned char *)malloc(length + 3);
    m[0] = 'U';
    word(m + 1, length);
    bcopy(text, m + 3, length);
    [self sendBytes:m length:length + 3];
    free(m);
    [window makeFirstResponder:pageView];
    return self;
}

/* The page asks for a file: an Open panel, then the file or "none". */
- sendFile
{
    id panel = [OpenPanel new];
    unsigned char header[4 + MAXPATHLEN], none[7] = { 'P', 0, 0, 0xFF, 0xFF, 0xFF, 0xFF };
    char path[2 * MAXPATHLEN + 2], buffer[8192];
    const char *const *names;
    struct stat info;
    int fd, count, length;

    [panel allowMultipleFiles:NO];
    if (![panel runModal] || !(names = [panel filenames]) || !names[0])
        return [self sendBytes:none length:7];
    sprintf(path, "%s/%s", [panel directory], names[0]);
    if (stat(path, &info) < 0 || (fd = open(path, O_RDONLY, 0)) < 0) {
        [self status:"Cannot read that file"];
        return [self sendBytes:none length:7];
    }
    length = strlen(names[0]);
    header[0] = 'P';
    word(header + 1, length);
    bcopy(names[0], header + 3, length);
    word(header + 3 + length, (info.st_size >> 16) & 0xFFFF);
    word(header + 5 + length, info.st_size & 0xFFFF);
    [self sendBytes:header length:7 + length];
    while ((count = read(fd, buffer, sizeof buffer)) > 0)
        [self sendBytes:(unsigned char *)buffer length:count];
    close(fd);
    return self;
}

/* Track frame completion without stopping the scroller from flushing its knob. */
- beginPicture
{
    drawing = YES;
    return self;
}

- endPicture
{
    drawing = NO;
    return self;
}

/* The page scrolled down by dy (up if negative): what is shown moves up by as much. */
- shiftBy:(int)dy
{
    NXRect r;
    NXPoint delta;
    int distance = dy < 0 ? -dy : dy;

    if (dy == 0 || distance >= pageHeight) return self;
    [self beginPicture];
    NXSetRect(&r, 0, dy < 0 ? distance : 0, pageWidth, pageHeight - distance);
    delta.x = 0;
    delta.y = dy;
    [pageView lockFocus];
    [pageView scrollRect:&r by:&delta];
    [pageView unlockFocus];
    return self;
}

/* Where the page is: the scroller's knob, or no knob when all of it is in view. */
- scrollTop:(long)top height:(long)height view:(long)view
{
    /* The pointer owns the knob while tracking; host positions arrive later. */
    if ([scroller isTracking]) return self;
    stale = YES;
    if (height > view && view > 0) {
        [scroller setEnabled:YES];
        [scroller setFloatValue:(float)top / (height - view) :(float)view / height];
    } else {
        [scroller setEnabled:NO];
    }
    return self;
}

/* A rectangle of the page: unpack it if need be and draw it. */
- drawRectX:(int)x y:(int)y width:(int)width height:(int)height packed:(int)packed
       data:(const unsigned char *)data length:(int)length
{
    int pixelBytes = depth == 8 ? 1 : depth == 24 ? 4 : 2;
    int rowBytes = depth == 2 ? (width + 3) / 4 : width * pixelBytes;
    int unit = depth == 2 ? 1 : packed == 2 ? 4 * pixelBytes : pixelBytes, need = rowBytes * height;
    const unsigned char *planes[5];
    NXRect rect;

    if (width <= 0 || height <= 0 || x + width > pageWidth + TILE || y + height > pageHeight + TILE) return self;
    [self beginPicture];
    if (need > pixelCapacity) {
        pixels = (unsigned char *)(pixels ? realloc(pixels, need) : malloc(need));
        pixelCapacity = need;
    }
    if (!packed) {
        if (length < need) return self;
        planes[0] = data;
    } else {
        const unsigned char *in = data, *end = data + length;
        unsigned char *out = pixels, *limit = pixels + need;

        while (in < end && out < limit) {
            int n = *in++;

            if (n < 128) {
                n = (n + 1) * unit;
                if (in + n > end || out + n > limit) break;
                bcopy(in, out, n);
                in += n;
                out += n;
            } else {
                n -= 126;
                if (in + unit > end || out + n * unit > limit) break;
                if (unit == 1) {
                    memset(out, in[0], n);
                    out += n;
                } else if (unit == 2) {
                    unsigned char a = in[0], b = in[1];

                    while (n-- > 0) { *out++ = a; *out++ = b; }
                } else {
                    while (n-- > 0) { bcopy(in, out, unit); out += unit; }
                }
                in += unit;
            }
        }
        if (out < limit) bzero(out, limit - out);
        planes[0] = pixels;
    }
    /* 256 colors (RGB 3-3-2) and thousands (RGB 5-6-5) are not formats NXDrawBitmap
     * takes: they are drawn as four components of 8 bits on a deep screen, else of 4. */
    if (depth == 8 || depth == 16) {
        int outBytes = deep ? 4 : 2, count = width * height;

        if (count * outBytes > expandedCapacity) {
            expandedCapacity = count * outBytes;
            expanded = (unsigned char *)(expanded ? realloc(expanded, expandedCapacity) : malloc(expandedCapacity));
        }
        expandColors(planes[0], expanded, count, depth, deep);
        planes[0] = expanded;
        rowBytes = width * outBytes;
    }
    planes[1] = planes[2] = planes[3] = planes[4] = 0;
    NXSetRect(&rect, x, pageHeight - y - height, width, height);
    [pageView lockFocus];
    if (depth == 2)
        NXDrawBitmap(&rect, width, height, 2, 1, 2, rowBytes, NO, NO, NX_OneIsWhiteColorSpace, planes);
    else if (depth == 24 || (deep && (depth == 8 || depth == 16)))
        NXDrawBitmap(&rect, width, height, 8, 4, 32, rowBytes, NO, YES, NX_RGBColorSpace, planes);
    else
        NXDrawBitmap(&rect, width, height, 4, 4, 16, rowBytes, NO, YES, NX_RGBColorSpace, planes);
    [pageView unlockFocus];
    return self;
}

/* A text message: 't' title, 'u' address, 's' status. */
- text:(int)letter :(const char *)text
{
    char name[600];

    switch (letter) {
    case 't':
        strncpy(title, text, sizeof title - 1);
        sprintf(name, "%s%sWebBrowser", title, title[0] ? " - " : "");
        [window setTitle:name];
        break;
    case 'u':
        /* Not while the address is being typed. */
        if (![addressField currentEditor]) [addressField setStringValue:text];
        break;
    case 's':
        [self status:text];
        break;
    }
    return self;
}

- startDownload:(const char *)name size:(unsigned long)size
{
    char folder[MAXPATHLEN], message[MAXPATHLEN + 40];
    const char *base = rindex(name, '/');

    base = base ? base + 1 : name;
    if (!base[0]) base = "download";
    sprintf(folder, "%s/Downloads", NXHomeDirectory());
    mkdir(folder, 0755);
    sprintf(fileName, "%s/%s", folder, base);
    file = open(fileName, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    fileRemaining = size;
    sprintf(message, "Downloading %s...", base);
    [self status:message];
    if (size == 0) [self finishDownload];
    return self;
}

- finishDownload
{
    char message[MAXPATHLEN + 40];

    if (file >= 0) close(file);
    sprintf(message, file >= 0 ? "Saved %s" : "Could not save %s", fileName);
    file = -1;
    [self status:message];
    return self;
}

/* How many bytes of `input` the message at its start takes, 0 if it is not all here. */
- (int)takeMessage
{
    unsigned char *m = input;
    int n = inputLength, length;

    if (n < 1) return 0;
    switch (m[0]) {
    case 'r':
        if (n < 14) return 0;
        length = (m[10] << 24) | (m[11] << 16) | (m[12] << 8) | m[13];
        if (n < 14 + length) return 0;
        [self drawRectX:(m[1] << 8) | m[2] y:(m[3] << 8) | m[4] width:(m[5] << 8) | m[6] height:(m[7] << 8) | m[8]
                 packed:m[9] data:m + 14 length:length];
        return 14 + length;
    case 'c':
        if (n < 3) return 0;
        [self shiftBy:(short)((m[1] << 8) | m[2])];
        return 3;
    case 'v':
        if (n < 13) return 0;
        [self scrollTop:long32(m + 1) height:long32(m + 5) view:long32(m + 9)];
        return 13;
    case 'b':
        if (n < 2) return 0;
        if (m[1] == 8 || m[1] == 12 || (deep && (m[1] == 16 || m[1] == 24))) {
            depth = m[1];
            [self status:depth == 8 ? "256 colors" : depth == 12 ? "4096 colors"
                        : depth == 16 ? "Thousands of colors" : "Millions of colors"];
        }
        return 2;
    case 'e':
        /* On the screen; then the Mac may send the next picture. */
        [self endPicture];
        [window flushWindow];
        NXPing();
        stale = NO;
        [self sendLetter:'A'];
        return 1;
    case 't': case 'u': case 's':
        if (n < 3) return 0;
        length = (m[1] << 8) | m[2];
        if (n < 3 + length) return 0;
        {
            char text[1024];
            int count = length < 1023 ? length : 1023;

            bcopy(m + 3, text, count);
            text[count] = 0;
            [self text:m[0] :text];
            stale = YES;
        }
        return 3 + length;
    case 'k':
        if (n < 5) return 0;
        length = long32(m + 1);
        if (n < 5 + length) return 0;
        [self copied:(char *)m + 5 length:length];
        return 5 + length;
    case 'p':
        if (n < 2) return 0;
        loading = m[1] < 100;
        [reloadButton setTitle:loading ? "Stop" : "Reload"];
        stale = YES;
        return 2;
    case 'n':
        if (n < 3) return 0;
        [backButton setEnabled:m[1] != 0];
        [forwardButton setEnabled:m[2] != 0];
        stale = YES;
        return 3;
    case 'f':
        /* After this message is out of the way: the panel runs its own event loop. */
        [self perform:@selector(sendFile) with:nil afterDelay:1 cancelPrevious:YES];
        return 1;
    case 'd':
        if (n < 3) return 0;
        length = (m[1] << 8) | m[2];
        if (n < 7 + length) return 0;
        {
            char name[MAXPATHLEN];
            int count = length < MAXPATHLEN - 1 ? length : MAXPATHLEN - 1;
            unsigned char *s = m + 3 + length;

            bcopy(m + 3, name, count);
            name[count] = 0;
            [self startDownload:name size:((unsigned long)s[0] << 24) | (s[1] << 16) | (s[2] << 8) | s[3]];
        }
        return 7 + length;
    default:
        /* Not a message: drop what is here. */
        return n;
    }
}

- readSocket
{
    int count, used;

    if (inputCapacity - inputLength < 16384) {
        inputCapacity += 65536;
        input = (unsigned char *)(input ? realloc(input, inputCapacity) : malloc(inputCapacity));
    }
    /* While the scroller's knob is dragged, a little at a time: the knob moves between the readings. */
    count = inputCapacity - inputLength;
    if ([scroller isTracking] && count > 8192) count = 8192;
    count = read(sock, input + inputLength, count);
    if (count <= 0) {
        if (count < 0 && errno == EINTR) return self;
        DPSRemoveFD(sock);
        close(sock);
        sock = -1;
        [self endPicture];
        [self status:"The connection to the Mac is closed."];
        return self;
    }
    inputLength += count;
    used = 0;
    for (;;) {
        int taken;

        /* A download's bytes go straight to its file. */
        if (fileRemaining > 0) {
            int n = inputLength - used;

            if (n <= 0) break;
            if ((unsigned long)n > fileRemaining) n = fileRemaining;
            if (file >= 0 && write(file, input + used, n) != n) { close(file); file = -1; }
            used += n;
            fileRemaining -= n;
            if (fileRemaining == 0) [self finishDownload];
            continue;
        }
        if (used > 0) {
            bcopy(input + used, input, inputLength - used);
            inputLength -= used;
            used = 0;
        }
        taken = [self takeMessage];
        if (taken == 0) break;
        used = taken;
    }
    if (used > 0) {
        bcopy(input + used, input, inputLength - used);
        inputLength -= used;
    }
    /* A picture is flushed where it ends; this is for what else was drawn. */
    if (stale && !drawing) {
        [window flushWindow];
        stale = NO;
    }
    return self;
}

- connect
{
    struct sockaddr_in address;
    struct hostent *host;
    int on = 1, size = 48 * 1024;

    bzero((char *)&address, sizeof address);
    address.sin_family = AF_INET;
    address.sin_port = htons(PORT);
    host = gethostbyname("mac");
    if (host) bcopy(host->h_addr, (char *)&address.sin_addr, host->h_length);
    else address.sin_addr.s_addr = inet_addr("10.7.4.1");
    sock = socket(AF_INET, SOCK_STREAM, 0);
    if (sock >= 0) {
        setsockopt(sock, SOL_SOCKET, SO_RCVBUF, (char *)&size, sizeof size);
        if (connect(sock, (struct sockaddr *)&address, sizeof address) < 0) {
            close(sock);
            sock = -1;
        }
    }
    if (sock < 0) {
        [self status:"Cannot reach the Mac: is MacXT's network on (Machine > Network)?"];
        return self;
    }
    setsockopt(sock, IPPROTO_TCP, TCP_NODELAY, (char *)&on, sizeof on);
    /* at the priority of modal loops, so that the page keeps up while the scroller's knob is dragged */
    DPSAddFD(sock, socketReady, (void *)self, NX_MODALRESPTHRESHOLD);
    [self sendSize:'H'];
    [self sendLetter:'C'];
    if (smoothing != 100) [self sendSmoothing];
    if (nextFonts) [self sendFonts];
    DPSAddTimedEntry(PLACE_SECONDS, lookAtPlace, (void *)self, NX_MODALRESPTHRESHOLD);
    [self status:"Connected to the Mac."];
    return self;
}

/* Places the views for the window's content size: NeXT's scroller on the left, then the
 * page, which takes the rest of the width. */
- layout
{
    NXRect content, r;
    float x;

    [[window contentView] getBounds:&content];
    pageWidth = (int)content.size.width - (int)NX_SCROLLERWIDTH - 1;
    /* Two-bit gray comes in bytes of four pixels. */
    if (!color) pageWidth &= ~3;
    pageHeight = content.size.height - TOOLBAR - STATUSBAR;
    NXSetRect(&r, 0, STATUSBAR, NX_SCROLLERWIDTH, pageHeight);
    [scroller setFrame:&r];
    NXSetRect(&r, NX_SCROLLERWIDTH + 1, STATUSBAR, pageWidth, pageHeight);
    [pageView setFrame:&r];
    NXSetRect(&r, 4, 2, content.size.width - 8, STATUSBAR - 4);
    [statusField setFrame:&r];
    x = 4;
    NXSetRect(&r, x, content.size.height - TOOLBAR + 3, 50, TOOLBAR - 6);
    [backButton setFrame:&r];
    r.origin.x = (x += 54); r.size.width = 66;
    [forwardButton setFrame:&r];
    r.origin.x = (x += 70); r.size.width = 60;
    [reloadButton setFrame:&r];
    r.origin.x = (x += 64); r.size.width = 40;
    [upButton setFrame:&r];
    r.origin.x = (x += 44); r.size.width = 50;
    [downButton setFrame:&r];
    r.origin.x = (x += 56); r.size.width = content.size.width - x - 4;
    [addressField setFrame:&r];
    return self;
}

- button:(const char *)name action:(SEL)action
{
    NXRect r = {{0, 0}, {50, 24}};
    id button = [[Button alloc] initFrame:&r title:name tag:0 target:self action:action key:0 enabled:YES];

    [[window contentView] addSubview:button];
    return button;
}

- makeMenu
{
    id menu = [[Menu alloc] initTitle:"WebBrowser"];
    id edit = [[Menu alloc] initTitle:"Edit"];
    id smooth = [[Menu alloc] initTitle:"Text Smoothing"];
    id colors = [[Menu alloc] initTitle:"Colors"];
    id fonts = [[Menu alloc] initTitle:"Fonts"];
    static const char *const percents[] = {"100%", "75%", "50%", "25%", "Off"};
    static const char *const colorNames[] = {"256 Colors", "4096 Colors", "Thousands", "Millions"};
    static const int colorDepths[] = {8, 12, 16, 24};
    id item;
    int i;

    [edit addItem:"Cut" action:@selector(cut:) keyEquivalent:'x'];
    [edit addItem:"Copy" action:@selector(copy:) keyEquivalent:'c'];
    [edit addItem:"Paste" action:@selector(paste:) keyEquivalent:'v'];
    [edit addItem:"Select All" action:@selector(selectAll:) keyEquivalent:'a'];
    [[menu addItem:"Info..." action:@selector(about:) keyEquivalent:0] setTarget:self];
    item = [menu addItem:"Edit" action:@selector(submenuAction:) keyEquivalent:0];
    [menu setSubmenu:edit forItem:item];
    nextFontItem = [fonts addItem:"NeXT" action:@selector(fonts:) keyEquivalent:0];
    [[nextFontItem setTarget:self] setTag:1];
    macFontItem = [fonts addItem:"Mac" action:@selector(fonts:) keyEquivalent:0];
    [[macFontItem setTarget:self] setTag:0];
    [macFontItem setState:1];
    [fonts sizeToFit];
    item = [menu addItem:"Fonts" action:@selector(submenuAction:) keyEquivalent:0];
    [menu setSubmenu:fonts forItem:item];
    for (i = 0; i < 5; i++)
        [[[smooth addItem:percents[i] action:@selector(smooth:) keyEquivalent:0] setTarget:self] setTag:100 - 25 * i];
    [smooth sizeToFit];
    item = [menu addItem:"Text Smoothing" action:@selector(submenuAction:) keyEquivalent:0];
    [menu setSubmenu:smooth forItem:item];
    /* Thousands and millions only on a screen with eight bits a component. */
    if (color) {
        for (i = 0; i < (deep ? 4 : 2); i++)
            [[[colors addItem:colorNames[i] action:@selector(colors:) keyEquivalent:0] setTarget:self] setTag:colorDepths[i]];
        [colors sizeToFit];
        item = [menu addItem:"Colors" action:@selector(submenuAction:) keyEquivalent:0];
        [menu setSubmenu:colors forItem:item];
    }
    liveItem = [menu addItem:"Live Page" action:@selector(live:) keyEquivalent:'l'];
    [liveItem setTarget:self];
    [liveItem setState:live];
    [[menu addItem:"Back" action:@selector(back:) keyEquivalent:'['] setTarget:self];
    [[menu addItem:"Forward" action:@selector(forward:) keyEquivalent:']'] setTarget:self];
    [[menu addItem:"Reload" action:@selector(reload:) keyEquivalent:'r'] setTarget:self];
    [[menu addItem:"Hide" action:@selector(hide:) keyEquivalent:'h'] setTarget:NXApp];
    [[menu addItem:"Quit" action:@selector(terminate:) keyEquivalent:'q'] setTarget:NXApp];
    [menu sizeToFit];
    [NXApp setMainMenu:menu];
    return self;
}

- appDidInit:sender
{
    NXRect content = {{120, 140}, {800 + NX_SCROLLERWIDTH + 1, 600 + TOOLBAR + STATUSBAR}};
    NXRect r = {{0, 0}, {100, 20}};
    NXSize minimum = {320 + NX_SCROLLERWIDTH + 1, 200 + TOOLBAR + STATUSBAR};
    const NXScreen *screen = [NXApp colorScreen];

    sock = -1;
    file = -1;
    smoothing = 100;
    nextFonts = 0;
    live = YES;
    color = screen && NXNumberOfColorComponents(NXColorSpaceFromDepth(screen->depth)) > 1;
    deep = color && NXBPSFromDepth(screen->depth) >= 8;
    depth = deep ? 24 : color ? 12 : 2;
    [self makeMenu];
    window = [[Window alloc] initContent:&content style:NX_RESIZEBARSTYLE backing:NX_BUFFERED
                              buttonMask:NX_CLOSEBUTTONMASK | NX_MINIATURIZEBUTTONMASK defer:NO];
    [window setTitle:"WebBrowser"];
    [window setMinSize:&minimum];
    [window setDelegate:self];
    backButton = [self button:"Back" action:@selector(back:)];
    forwardButton = [self button:"Forward" action:@selector(forward:)];
    reloadButton = [self button:"Reload" action:@selector(reload:)];
    upButton = [self button:"Up" action:@selector(pageUp:)];
    downButton = [self button:"Down" action:@selector(pageDown:)];
    [backButton setEnabled:NO];
    [forwardButton setEnabled:NO];
    addressField = [[TextField alloc] initFrame:&r];
    [addressField setEditable:YES];
    [addressField setBezeled:YES];
    [addressField setBackgroundGray:NX_WHITE];
    [addressField setTarget:self];
    [addressField setAction:@selector(go:)];
    [[window contentView] addSubview:addressField];
    statusField = [[TextField alloc] initFrame:&r];
    [statusField setEditable:NO];
    [statusField setSelectable:NO];
    [statusField setBezeled:NO];
    [statusField setBackgroundGray:NX_LTGRAY];
    [[window contentView] addSubview:statusField];
    pageView = [[PageView alloc] initFrame:&r browser:self];
    [[window contentView] addSubview:pageView];
    NXSetRect(&r, 0, STATUSBAR, NX_SCROLLERWIDTH, 600);
    scroller = [[BrowserScroller alloc] initFrame:&r];
    [scroller setTarget:self];
    [scroller setAction:@selector(scroll:)];
    [scroller setEnabled:NO];
    [[window contentView] addSubview:scroller];
    [self layout];
    [window addToEventMask:NX_MOUSEMOVEDMASK | NX_KEYUPMASK];
    [window makeFirstResponder:pageView];
    [window display];
    [window makeKeyAndOrderFront:self];
    [self connect];
    return self;
}

/* The window's delegate: a new size is a new page size. */
- windowDidResize:sender
{
    [self layout];
    [window display];
    [self sendSize:'S'];
    return self;
}

- windowWillClose:sender
{
    [NXApp terminate:self];
    return self;
}

@end

int main(int argc, char *argv[])
{
    NXApp = [Application new];
    [NXApp setDelegate:[[Browser alloc] init]];
    [NXApp run];
    [NXApp free];
    return 0;
}
