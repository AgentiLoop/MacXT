/* arrays PROGRAM INPUT OUTPUT: gives the DSP program the words of INPUT and writes the 1026
   words it answers to OUTPUT. For Tests/MacXTTests/DSPGuestTests.swift. */
#import <sound/sound.h>
#import <sound/sounddriver.h>
#import <mach/mach.h>
#import <libc.h>
#import <stdio.h>

#define SENT 544
#define ANSWERED 1026
#define PIECE 256

static void must(int error, char *step)
{
    if (!error) return;
    printf("%s: error %d\n", step, error);
    exit(1);
}

int main(int argc, char **argv)
{
    static int words[SENT];
    SNDSoundStruct *core;
    port_t dev = PORT_NULL, owner = PORT_NULL, cmd = PORT_NULL;
    int *piece, at, n;
    FILE *f;

    if (argc != 4 || !(f = fopen(argv[2], "r")) || fread(words, 4, SENT, f) != SENT) return 2;
    /* INPUT stays open: closed here, NeXT's library faults after the DSP is released. */
    if (!(f = fopen(argv[3], "w"))) return 2;
    must(SNDReadDSPfile(argv[1], &core, NULL), "read program");
    must(SNDAcquire(SND_ACCESS_DSP, 0, 0, 0, NULL_NEGOTIATION_FUN, 0, &dev, &owner), "acquire");
    must(snddriver_get_dsp_cmd_port(dev, owner, &cmd), "command port");
    must(snddriver_dsp_protocol(dev, owner, SNDDRIVER_DSP_PROTO_RAW), "protocol");
    must(SNDBootDSP(dev, owner, core), "boot");
    for (at = 0; at < SENT; at += n) {
        n = SENT - at < PIECE ? SENT - at : PIECE;
        must(snddriver_dsp_write(cmd, words + at, n, 4, SNDDRIVER_MED_PRIORITY), "write");
    }
    usleep(500000);     /* the DSP does not say when it is done */
    for (at = 0; at < ANSWERED; at += n) {
        n = ANSWERED - at < PIECE ? ANSWERED - at : PIECE;
        must(snddriver_dsp_read_data(cmd, (void **)&piece, n, 4, SNDDRIVER_MED_PRIORITY), "read");
        fwrite(piece, 4, n, f);
    }
    must(SNDRelease(SND_ACCESS_DSP, dev, owner), "release");
    return fclose(f);
}
