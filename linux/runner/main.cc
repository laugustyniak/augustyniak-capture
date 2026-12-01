#include "my_application.h"

#include <cstring>

int main(int argc, char** argv) {
  if (argc == 2 &&
      std::strcmp(argv[1],
                  "--restore-legacy-recording-shortcut-on-eof") == 0) {
    return run_legacy_recording_shortcut_watchdog();
  }
  g_autoptr(MyApplication) app = my_application_new();
  return g_application_run(G_APPLICATION(app), argc, argv);
}
