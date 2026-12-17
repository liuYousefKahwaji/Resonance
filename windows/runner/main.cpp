#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include "flutter_window.h"
#include "resonance_app_identity.h"
#include "utils.h"
#include "update_recovery.h"
#include "startup_settings.h"

// ─────────────────────────────────────────────────────────────────────────
// Single-instance enforcement.
//
// A named mutex is created on launch. If it already exists, another
// instance of Resonance is already running, so instead of opening a
// second window we find that instance's window and bring it to the
// foreground, then exit immediately WITHOUT constructing FlutterWindow
// (constructing it is what actually creates the visible second window -
// this must happen before that point).
//
// kMutexName must be globally unique enough to not collide with other
// apps; a GUID-style string is used for that reason.
// ─────────────────────────────────────────────────────────────────────────
namespace {

#ifdef RESONANCE_UPDATE_TEST
constexpr wchar_t kMutexName[] = L"Resonance_UpdateTest_Mutex_8F3D2A1C";
constexpr wchar_t kWindowTitle[] = L"Resonance Update Test";
#else
constexpr wchar_t kMutexName[] = L"Resonance_SingleInstance_Mutex_8F3D2A1C";
constexpr wchar_t kWindowTitle[] = L"Resonance";
#endif

// Brings an already-running instance's window to the foreground.
// Handles the case where it's minimized (restores it first) and the
// common Windows "foreground lock" issue (AttachThreadInput trick) that
// can otherwise silently make SetForegroundWindow a no-op.
void FocusExistingInstance() {
  const auto args = GetCommandLineArguments();
  const std::string file = args.size() == 2 && args.front() == "--open-file" ? args.back() :
      args.size() == 1 && args.front().find("--") != 0 ? args.front() : "";
  int retries = file.empty() ? 0 : 80;
  do {
  HWND existing = nullptr;
  EnumWindows([](HWND window, LPARAM output) -> BOOL {
    if (GetPropW(window, kMutexName) != nullptr) {
      *reinterpret_cast<HWND*>(output) = window;
      return FALSE;
    }
    return TRUE;
  }, reinterpret_cast<LPARAM>(&existing));
  if (!existing && !file.empty() && retries > 0) { Sleep(50); continue; }
  if (!existing && file.empty()) existing = FindWindow(nullptr, kWindowTitle);
  if (!file.empty()) {
    DWORD_PTR accepted = 0;
    COPYDATASTRUCT data{0x5245534f, static_cast<DWORD>(file.size()), const_cast<char*>(file.data())};
    if (!existing || !SendMessageTimeoutW(existing, WM_COPYDATA, 0, reinterpret_cast<LPARAM>(&data),
        SMTO_ABORTIFHUNG | SMTO_BLOCK, 3000, &accepted) || !accepted) {
      MessageBoxW(nullptr, L"Could not open the file. Try Open file in the library.", kWindowTitle, MB_OK);
    }
  }
  if (!existing) {
    return;
  }

  // Close-to-tray hides a normal window without marking it minimized.
  // Explicitly show either state before asking Windows to focus it.
  ShowWindow(existing, IsIconic(existing) ? SW_RESTORE : SW_SHOW);

  // SetForegroundWindow can silently fail if the calling process isn't
  // allowed to steal focus. Temporarily attaching this thread's input
  // queue to the target window's foreground thread works around that.
  DWORD foreground_thread = GetWindowThreadProcessId(GetForegroundWindow(), nullptr);
  DWORD current_thread = GetCurrentThreadId();

  if (foreground_thread != current_thread) {
    AttachThreadInput(current_thread, foreground_thread, TRUE);
    SetForegroundWindow(existing);
    AttachThreadInput(current_thread, foreground_thread, FALSE);
  } else {
    SetForegroundWindow(existing);
  }

  BringWindowToTop(existing);
  break;
  } while (retries-- > 0);
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                       _In_ wchar_t *command_line, _In_ int show_command) {
  // Single-instance check happens FIRST, before any Flutter/window setup.
  HANDLE instance_mutex = CreateMutex(nullptr, TRUE, kMutexName);
  if (instance_mutex != nullptr && GetLastError() == ERROR_ALREADY_EXISTS) {
    FocusExistingInstance();
    CloseHandle(instance_mutex);
    return 0;
  }
  if (RecoverInterruptedUpdate(GetCommandLineArguments())) {
    if (instance_mutex != nullptr) CloseHandle(instance_mutex);
    return 0;
  }

  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
  resonance::RegisterAppIdentity();

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  for (const auto& argument : command_line_arguments) {
    if (argument == "--launch-on-startup") {
      const auto directory = resonance::ExecutableDirectory();
      if (!directory.empty()) SetCurrentDirectoryW(directory.c_str());
      break;
    }
  }
  flutter::DartProject project(L"data");
  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  if (!window.Create(kWindowTitle, origin, size)) {
    if (instance_mutex != nullptr) CloseHandle(instance_mutex);
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);
  SetPropW(window.GetHandle(), kMutexName, reinterpret_cast<HANDLE>(1));

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  LogWindowsShutdownEvent("Win32 message loop ended; final runner exit");

  ::CoUninitialize();

  if (instance_mutex != nullptr) {
    CloseHandle(instance_mutex);
  }

  return EXIT_SUCCESS;
}
