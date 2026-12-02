#include "wayland_gl_probe.h"

#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <gtk/gtk.h>
#include <wayland-client.h>

namespace {

bool has_value(const char* name) {
  const char* value = g_getenv(name);
  return value != nullptr && value[0] != '\0';
}

bool has_client_extension(const char* name) {
  const char* extensions = eglQueryString(EGL_NO_DISPLAY, EGL_EXTENSIONS);
  if (extensions == nullptr)
    return false;
  g_auto(GStrv) tokens = g_strsplit(extensions, " ", -1);
  return g_strv_contains(tokens, name);
}

EGLDisplay wayland_egl_display(wl_display* display) {
  if (has_client_extension("EGL_KHR_platform_base")) {
    auto get_platform_display = reinterpret_cast<PFNEGLGETPLATFORMDISPLAYPROC>(
        eglGetProcAddress("eglGetPlatformDisplay"));
    if (get_platform_display == nullptr)
      return EGL_NO_DISPLAY;
    return get_platform_display(EGL_PLATFORM_WAYLAND_KHR, display, nullptr);
  }
  if (has_client_extension("EGL_EXT_platform_base")) {
    auto get_platform_display =
        reinterpret_cast<PFNEGLGETPLATFORMDISPLAYEXTPROC>(
            eglGetProcAddress("eglGetPlatformDisplayEXT"));
    if (get_platform_display == nullptr)
      return EGL_NO_DISPLAY;
    return get_platform_display(EGL_PLATFORM_WAYLAND_EXT, display, nullptr);
  }
  return eglGetDisplay(reinterpret_cast<EGLNativeDisplayType>(display));
}

bool gdk_wayland_gl_has_config() {
  wl_display* display = wl_display_connect(nullptr);
  if (display == nullptr)
    return true;

  bool usable = false;
  EGLDisplay egl_display = wayland_egl_display(display);
  if (egl_display != EGL_NO_DISPLAY &&
      eglInitialize(egl_display, nullptr, nullptr)) {
    const EGLint attributes[] = {
        EGL_SURFACE_TYPE,
        EGL_WINDOW_BIT,
        EGL_COLOR_BUFFER_TYPE,
        EGL_RGB_BUFFER,
        EGL_RED_SIZE,
        1,
        EGL_GREEN_SIZE,
        1,
        EGL_BLUE_SIZE,
        1,
        EGL_ALPHA_SIZE,
        0,
        EGL_NONE,
    };
    EGLint count = 0;
    usable = eglChooseConfig(egl_display, attributes, nullptr, 0, &count) &&
             count > 0;
    eglTerminate(egl_display);
  }
  wl_display_disconnect(display);
  return usable;
}

}

void prefer_x11_when_wayland_gl_is_unusable() {
  if (has_value("GDK_BACKEND") || has_value("WAYLAND_SOCKET"))
    return;
  if (!has_value("WAYLAND_DISPLAY") || !has_value("DISPLAY"))
    return;
  if (gdk_wayland_gl_has_config())
    return;
  g_message(
      "GTK cannot create an OpenGL context on Wayland here; using X11 "
      "instead.");
  gdk_set_allowed_backends("x11");
}
