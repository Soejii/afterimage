#include "my_application.h"
#include "wayland_gl_probe.h"

int main(int argc, char** argv) {
  prefer_x11_when_wayland_gl_is_unusable();
  g_autoptr(MyApplication) app = my_application_new();
  return g_application_run(G_APPLICATION(app), argc, argv);
}
