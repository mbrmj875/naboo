#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>

#include <memory>
#include <string>

#include "win32_window.h"

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

  // خطة الاستيراد (المرحلة 5): ملف جاء من «فتح بواسطة» عند تشغيل البرنامج.
  void SetPendingImportFile(const std::string& utf8_path) {
    pending_import_path_ = utf8_path;
  }

  // معرّف رسالة WM_COPYDATA التي ترسل بها نسخة ثانية مسار الملف للنسخة المفتوحة.
  static constexpr ULONG_PTR kImportFileMessageId = 0x4E424946;  // 'NBIF'

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;

  // قناة naboo/shared_file (نفس أندرويد وآيفون): Dart يسحب المسار بـ takePending.
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      import_channel_;
  std::string pending_import_path_;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
