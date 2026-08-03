#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifdef _WIN32
#include <io.h>
#include <windows.h>
#include <winhttp.h>
#define isatty _isatty
#define STDIN_FILENO 0
#else
#include <fcntl.h>
#include <sys/file.h>
#include <unistd.h>
#endif

void Http_Get(char *url) { (void)url; }

#ifdef _WIN32
bool canLockFile(HANDLE file) {
  OVERLAPPED ov = {0};
  if (LockFileEx(file, LOCKFILE_EXCLUSIVE_LOCK, 0, MAXDWORD, MAXDWORD, &ov)) {
    UnlockFileEx(file, 0, MAXDWORD, MAXDWORD, &ov);
    return true;
  }
  return false;
}
#else
bool canLockFile(int fd) {
  if (flock(fd, LOCK_EX | LOCK_NB) == 0) {
    flock(fd, LOCK_UN);
    return true;
  }
  return false;
}
#endif

/**
 * 获取运行的exe所在目录
 */
void GetProgramDirectory(char *directory, size_t size) {
#ifdef _WIN32
  char path[MAX_PATH];
  GetModuleFileNameA(NULL, path, MAX_PATH);
  char *lastSlash = strrchr(path, '\\');
#else
  char path[4096];
  ssize_t len = readlink("/proc/self/exe", path, sizeof(path) - 1);
  if (len == -1) {
    if (size > 0)
      directory[0] = '\0';
    return;
  }
  path[len] = '\0';
  char *lastSlash = strrchr(path, '/');
#endif
  if (lastSlash != NULL) {
    size_t dirLength = lastSlash - path + 1;
    if (dirLength < size) {
      strncpy(directory, path, dirLength);
      directory[dirLength] = '\0';
    }
  } else if (size > 0) {
    directory[0] = '\0';
  }
}

// IDYES=6
int confirm(const char *title, const char *message) {
#ifdef _WIN32
  return MessageBox(NULL, message, title, MB_YESNO | MB_ICONQUESTION);
#else
  // 非终端环境（如 xmake run）直接返回默认值，避免阻塞
  if (!isatty(STDIN_FILENO)) {
    fprintf(stdout, "[%s] %s\n", title, message);
    return 7; // IDNO
  }
  fprintf(stdout, "[%s] %s (y/N): ", title, message);
  fflush(stdout);
  int ch = getchar();
  // 清空剩余的输入缓冲区
  if (ch != '\n' && ch != EOF) {
    int c;
    while ((c = getchar()) != '\n' && c != EOF)
      ;
  }
  return (ch == 'y' || ch == 'Y') ? 6 : 7; // 6=IDYES, 7=IDNO
#endif
}

void system_exit() { exit(0); }