#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

// zsign.cpp is compiled with -Dmain=zsign_main, so its main() becomes zsign_main().
int zsign_main(int argc, char *argv[]);

extern "C" int rj_zsign(int argc, char **argv) {
    // zsign unzips the IPA into /tmp by default, and an iOS app cannot write there
    // ("Unzip failed!"). zsign has a -t option for the temp folder, so give it the app's own one.
    bool hasTemp = false;
    for (int i = 0; i < argc; i++) {
        if (strcmp(argv[i], "-t") == 0 || strcmp(argv[i], "--temp_folder") == 0) { hasTemp = true; break; }
    }

    std::string tmp;
    const char *env = getenv("TMPDIR");
    tmp = env ? env : "/tmp";
    while (tmp.size() > 1 && tmp.back() == '/') tmp.pop_back();

    std::string optT = "-t";
    std::vector<char *> args(argv, argv + argc);
    if (!hasTemp && argc >= 1) {
        args.insert(args.begin() + 1, &optT[0]);
        args.insert(args.begin() + 2, &tmp[0]);
    }
    args.push_back(nullptr);
    return zsign_main((int)args.size() - 1, args.data());
}
