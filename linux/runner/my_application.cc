#include "my_application.h"

#include <flutter_linux/flutter_linux.h>
#ifdef GDK_WINDOWING_X11
#include <gdk/gdkx.h>
#endif

#include "flutter/generated_plugin_registrant.h"

#include <string.h>

// 应用显示名（窗口标题）。由构建系统（CMake）注入：改名版打包时
// APP_BRAND_NAME=SixChat，默认 "XChat"。
#ifndef APP_BRAND_NAME
#define APP_BRAND_NAME "XChat"
#endif

// 应用图标：与侧边栏左上角的品牌标记一致（assets/icons/app_icon.png）。
//
// 这里只做「进程内」的事：把打包进 bundle 的 PNG 设为窗口图标，标题栏 /
// X11 窗口管理器因此显示应用自己的图标。**不要**在这里往用户图标主题
// （~/.local/share/icons/hicolor）写文件或 index.theme —— 用户级目录优先级
// 高于 /usr/share，一旦那里出现自己的 index.theme 就会整体顶替系统 hicolor
// 主题，全桌面图标兜底失效，开始菜单会出现空白 / 齿轮图标，甚至条目点不开。
// 开始菜单与 Dock 的图标由 .desktop 条目的 Icon= 决定，见
// linux/runner/resources/com.yimo.xchat.desktop.in 与 dist/build_deb.sh。
static gchar* find_app_icon() {
  // 优先按可执行文件位置推断（安装后的 bundle：<prefix>/xchat +
  // <prefix>/data/flutter_assets/...），其次按当前工作目录（flutter run）。
  g_autofree gchar* exe = g_file_read_link("/proc/self/exe", nullptr);
  if (exe != nullptr) {
    g_autofree gchar* dir = g_path_get_dirname(exe);
    const gchar* relative[] = {"data/flutter_assets/assets/icons/app_icon.png",
                                "../data/flutter_assets/assets/icons/app_icon.png",
                                nullptr};
    for (gint i = 0; relative[i] != nullptr; i++) {
      g_autofree gchar* candidate =
          g_build_filename(dir, relative[i], nullptr);
      if (g_file_test(candidate, G_FILE_TEST_EXISTS)) {
        return g_steal_pointer(&candidate);
      }
    }
  }

  // 兜底：按工作目录找（bundle 根目录启动时可用）。
  const gchar* fallback = "data/flutter_assets/assets/icons/app_icon.png";
  if (g_file_test(fallback, G_FILE_TEST_EXISTS)) {
    return g_strdup(fallback);
  }
  return nullptr;
}

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

// Called when first Flutter frame received.
static void first_frame_cb(MyApplication* self, FlView* view) {
  gtk_widget_show(gtk_widget_get_toplevel(GTK_WIDGET(view)));
}

// 媒体元素的「全屏」请求（HTML5 <video> 控件上的那个按钮）在 WebKitGTK 里的
// 默认处理是 **把宿主 GtkWindow 直接 gtk_window_fullscreen()**：
// 结果是整个应用被甩进全屏，而 WebView 的尺寸仍由 Flutter 的布局决定（视频
// 画面一点没变大）；CSD 头栏在全屏态下不显示窗口按钮，于是「回不到原大小」。
// 本应用没有任何需要全屏的界面，所以这里一律否决宿主窗口的全屏态：
// 视频只会在它自己的 WebView 区域里铺满，窗口尺寸不动，再点一次即还原。
static gboolean on_window_state_event(GtkWidget* widget,
                                      GdkEvent* event,
                                      gpointer user_data) {
  (void)user_data;
  GdkEventWindowState* state = reinterpret_cast<GdkEventWindowState*>(event);
  if ((state->changed_mask & GDK_WINDOW_STATE_FULLSCREEN) != 0 &&
      (state->new_window_state & GDK_WINDOW_STATE_FULLSCREEN) != 0) {
    gtk_window_unfullscreen(GTK_WINDOW(widget));
  }
  // FALSE = 继续把事件交给 GTK / FlView 处理。
  return FALSE;
}

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);
  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));

  // 窗口图标（标题栏 / X11 窗口管理器用）：没有它会显示通用齿轮图标。
  // 只在进程内生效，不写任何用户目录、也不动图标主题。
  g_autofree gchar* icon_path = find_app_icon();
  g_autoptr(GdkPixbuf) app_icon =
      icon_path != nullptr ? gdk_pixbuf_new_from_file(icon_path, nullptr)
                           : nullptr;
  if (app_icon != nullptr) {
    gtk_window_set_icon(window, app_icon);
  }

  // Use a header bar when running in GNOME as this is the common style used
  // by applications and is the setup most users will be using (e.g. Ubuntu
  // desktop).
  // If running on X and not using GNOME then just use a traditional title bar
  // in case the window manager does more exotic layout, e.g. tiling.
  // If running on Wayland assume the header bar will work (may need changing
  // if future cases occur).
  gboolean use_header_bar = TRUE;
#ifdef GDK_WINDOWING_X11
  GdkScreen* screen = gtk_window_get_screen(window);
  if (GDK_IS_X11_SCREEN(screen)) {
    const gchar* wm_name = gdk_x11_screen_get_window_manager_name(screen);
    if (g_strcmp0(wm_name, "GNOME Shell") != 0) {
      use_header_bar = FALSE;
    }
  }
#endif
  if (use_header_bar) {
    GtkHeaderBar* header_bar = GTK_HEADER_BAR(gtk_header_bar_new());
    gtk_widget_show(GTK_WIDGET(header_bar));
    gtk_header_bar_set_title(header_bar, APP_BRAND_NAME);
    gtk_header_bar_set_show_close_button(header_bar, TRUE);
    gtk_window_set_titlebar(window, GTK_WIDGET(header_bar));
  } else {
    gtk_window_set_title(window, APP_BRAND_NAME);
  }

  gtk_window_set_default_size(window, 1280, 720);
  // 否决来自 WebView 的宿主窗口全屏（见 on_window_state_event 上方注释）。
  g_signal_connect(window, "window-state-event",
                   G_CALLBACK(on_window_state_event), nullptr);

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(
      project, self->dart_entrypoint_arguments);

  FlView* view = fl_view_new(project);
  GdkRGBA background_color;
  // Background defaults to black, override it here if necessary, e.g. #00000000
  // for transparent.
  gdk_rgba_parse(&background_color, "#000000");
  fl_view_set_background_color(view, &background_color);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));

  // Show the window when Flutter renders.
  // Requires the view to be realized so we can start rendering.
  g_signal_connect_swapped(view, "first-frame", G_CALLBACK(first_frame_cb),
                           self);
  gtk_widget_realize(GTK_WIDGET(view));

  fl_register_plugins(FL_PLUGIN_REGISTRY(view));

  gtk_widget_grab_focus(GTK_WIDGET(view));
}

// Implements GApplication::local_command_line.
static gboolean my_application_local_command_line(GApplication* application,
                                                  gchar*** arguments,
                                                  int* exit_status) {
  MyApplication* self = MY_APPLICATION(application);
  // Strip out the first argument as it is the binary name.
  self->dart_entrypoint_arguments = g_strdupv(*arguments + 1);

  g_autoptr(GError) error = nullptr;
  if (!g_application_register(application, nullptr, &error)) {
    g_warning("Failed to register: %s", error->message);
    *exit_status = 1;
    return TRUE;
  }

  g_application_activate(application);
  *exit_status = 0;

  return TRUE;
}

// Implements GApplication::startup.
static void my_application_startup(GApplication* application) {
  // MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application startup.

  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);
}

// Implements GApplication::shutdown.
static void my_application_shutdown(GApplication* application) {
  // MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application shutdown.

  G_APPLICATION_CLASS(my_application_parent_class)->shutdown(application);
}

// Implements GObject::dispose.
static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
  G_OBJECT_CLASS(my_application_parent_class)->dispose(object);
}

static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->activate = my_application_activate;
  G_APPLICATION_CLASS(klass)->local_command_line =
      my_application_local_command_line;
  G_APPLICATION_CLASS(klass)->startup = my_application_startup;
  G_APPLICATION_CLASS(klass)->shutdown = my_application_shutdown;
  G_OBJECT_CLASS(klass)->dispose = my_application_dispose;
}

static void my_application_init(MyApplication* self) {}

MyApplication* my_application_new() {
  // Set the program name to the application ID, which helps various systems
  // like GTK and desktop environments map this running application to its
  // corresponding .desktop file. This ensures better integration by allowing
  // the application to be recognized beyond its binary name.
  g_set_prgname(APPLICATION_ID);

  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", APPLICATION_ID, "flags",
                                     G_APPLICATION_NON_UNIQUE, nullptr));
}
