// duo_take SECONDS ANGLE [SECONDS ANGLE ...]: the hinge along a timeline, linear between the points, posted 60 times a
// second against absolute deadlines, so a move of 4 s takes 4 s. The first angle is held from the start.
// Prints the worst lateness of a step, the proof that the move was even.
#define main duo_fold_main
#include "../duo-kit/duo_fold.c"
#undef main
#include <time.h>
static double now_s(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e9; }
int main(int argc, char **argv) {
    int n = (argc - 1) / 2;
    if (n < 2 || argc % 2 == 0) { fprintf(stderr, "usage: duo_take t0 a0 t1 a1 ...\n"); return 64; }
    IOHIDEventSystemClientRef client = IOHIDEventSystemClientCreateWithType(NULL, kClientTypeSimple, NULL);
    if (!client) return 1;
    double start = now_s(), worst = 0, end = atof(argv[1 + 2 * (n - 1)]);
    int late = 0, steps = (int)round(end * 60), leg = 0; double last = -1;
    for (int i = 0; i <= steps; i++) {
        double t = i / 60.0, wait = start + t - now_s();
        if (wait > 0) usleep((useconds_t)(wait * 1e6));
        double l = now_s() - start - t; if (l > worst) worst = l; if (l > 0.017) late++;
        while (leg < n - 2 && t > atof(argv[1 + 2 * (leg + 1)])) leg++;
        double t0 = atof(argv[1 + 2 * leg]), a0 = atof(argv[2 + 2 * leg]), t1 = atof(argv[3 + 2 * leg]), a1 = atof(argv[4 + 2 * leg]);
        double k = t1 > t0 ? (t - t0) / (t1 - t0) : 1; if (k < 0) k = 0; if (k > 1) k = 1;
        double a = clamp_angle(a0 + (a1 - a0) * k);
        if (a != last) { post_angle(client, a); last = a; }
    }
    printf("timeline %.2f s in %.2f s, worst step %.1f ms late, %d of %d over 17 ms\n", end, now_s() - start, worst * 1e3, late, steps + 1);
    usleep(kSettleMicros); CFRelease(client); return 0;
}
