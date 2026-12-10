#include "my_application.h"

#include <stdlib.h>

// 让 WebKitGTK（webview_all 在 Linux 上用的系统 WebView）不要走 GBM/EGL 显卡路径。
//
// 背景：libwebkit2gtk 在合成页面 / 播媒体 / 建 WebGL 上下文时会去建一个
// GBM EGL display；本机的 EGL 起不来时（NVIDIA 专有驱动 + mesa 没有对应 DRI
// 驱动是最常见的组合：`libEGL warning: pci id … driver (null)` /
// `DRI2: failed to create screen`），
// WebCore::GraphicsContextGLTextureMapperGBM::prepareForDisplay() 的处理是
//   "Could not create GBM EGL display: EGL_NOT_INITIALIZED. Aborting..."
// 直接 **abort() 掉整个进程**（不是子进程崩溃，Dart 侧 try/catch 完全抓不住）。
// 现象即「资源查看器里双击音频/视频 → 程序异常退出」。
//
// 这四个开关各自关掉一条会建 GBM EGL 的路径（dmabuf 合成器 / GBM 缓冲分配 /
// GStreamer GL 视频 sink / WebGL），代价是页面合成与视频回退到共享内存（CPU），
// 对「本地媒体播放」和「网页正文抽取」两种用途没有可感知影响。
// 已实测：设 WEBKIT_WEB_RENDER_DEVICE_FILE 强制走 GBM 时，前两个开关能挡下 abort，
// 常被推荐的 WEBKIT_DISABLE_COMPOSITING_MODE 反而挡不下。
//
// overwrite=0：用户自己导出过同名变量时以用户为准（也方便临时关掉做对比）。
// 想回硬解/硬件合成做对比实验：export XCHAT_WEBKIT_HW_ACCEL=1 即一个都不设。
static void disable_webkit_gbm_rendering(void) {
  static const char *const vars[][2] = {
      {"WEBKIT_DISABLE_DMABUF_RENDERER", "1"},
      {"WEBKIT_DMABUF_RENDERER_DISABLE_GBM", "1"},
      {"WEBKIT_GST_DISABLE_GL_SINK", "1"},
      {"WEBKIT_WEBGL_DISABLE_GBM", "1"},
  };
  if (getenv("XCHAT_WEBKIT_HW_ACCEL") != NULL) {
    return;
  }
  const size_t count = sizeof(vars) / sizeof(vars[0]);
  for (size_t i = 0; i < count; i++) {
    setenv(vars[i][0], vars[i][1], 0);
  }
}

int main(int argc, char** argv) {
  disable_webkit_gbm_rendering();
  g_autoptr(MyApplication) app = my_application_new();
  return g_application_run(G_APPLICATION(app), argc, argv);
}
