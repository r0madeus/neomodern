#include "my_application.h"

#include <clocale>
#include <cstdlib>

int main(int argc, char** argv) {
  // Flutter 3.50's experimental Linux Impeller (OpenGLESSDF) backend can render
  // a solid black surface on Wayland / Mesa setups. Default to the mature Skia
  // OpenGL renderer unless the caller explicitly configured engine switches.
  if (std::getenv("FLUTTER_ENGINE_SWITCHES") == nullptr) {
    setenv("FLUTTER_ENGINE_SWITCHES", "1", 0);
    setenv("FLUTTER_ENGINE_SWITCH_1", "enable-impeller=false", 0);
  }
  std::setlocale(LC_NUMERIC, "C");

  g_autoptr(MyApplication) app = my_application_new();
  return g_application_run(G_APPLICATION(app), argc, argv);
}
