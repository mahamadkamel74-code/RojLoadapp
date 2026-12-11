// zsign.cpp is compiled with -Dmain=zsign_main, so its main() becomes zsign_main().
int zsign_main(int argc, char *argv[]);

extern "C" int rj_zsign(int argc, char **argv) {
    return zsign_main(argc, argv);
}
