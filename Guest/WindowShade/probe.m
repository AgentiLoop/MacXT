#import <appkit/appkit.h>
#import <dpsclient/wraps.h>
#import <libc.h>
/* probe: list | place win x y w h | order win op | mouse */
int main(int argc, char **argv)
{
    int n = 0, i, w[512], owner, level, found, did, b;
    float x, y, ww, hh, lx, ly;
    [Application new];
    if (argc < 2 || !strcmp(argv[1], "list")) {
        PScountwindowlist(0, &n);
        DPSFlush();
        printf("count=%d\n", n);
        if (n > 512) n = 512;
        PSwindowlist(0, n, w);
        DPSFlush();
        for (i = 0; i < n; i++) {
            PScurrentowner(w[i], &owner);
            PScurrentwindowlevel(w[i], &level);
            PScurrentwindowbounds(w[i], &x, &y, &ww, &hh);
            DPSFlush();
            printf("win %d owner %d level %d  %g %g %g %g\n", w[i], owner, level, x, y, ww, hh);
        }
    } else if (!strcmp(argv[1], "place")) {
        PSplacewindow(atof(argv[3]), atof(argv[4]), atof(argv[5]), atof(argv[6]), atoi(argv[2]));
        DPSFlush();
        PScurrentwindowbounds(atoi(argv[2]), &x, &y, &ww, &hh);
        DPSFlush();
        printf("now %g %g %g %g\n", x, y, ww, hh);
    } else if (!strcmp(argv[1], "mouse")) {
        for (i = 0; i < 20; i++) {
            PScurrentmouse(0, &x, &y);
            PSbuttondown(&b);
            PSfindwindow(x, y, NX_BELOW, 0, &lx, &ly, &found, &did);
            DPSFlush();
            printf("mouse %g %g button %d win %d did %d local %g %g\n", x, y, b, found, did, lx, ly);
            usleep(500000);
        }
    }
    return 0;
}
