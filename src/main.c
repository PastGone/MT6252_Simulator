#include "main.h"
#include "my_lib.c"
#include "mysocket.c"
#include "myui.c"
#include "sim.c"

// 跨平台通知弹窗：直接用 SDL2 自带 API，免写平台专属代码
static void show_notification(const char *title, const char *message) {
    if (SDL_ShowSimpleMessageBox(SDL_MESSAGEBOX_WARNING, title, message, NULL) != 0) {
        fprintf(stdout, "[%s] %s\n", title, message); // 无显示环境退化为打印
    }
}

// 资源路径解析：优先相对"可执行文件所在目录"解析，找不到则退回"当前工作目录"
// 这样"二进制 + Rom/ 文件夹"放到任意位置都能运行（SDL_GetBasePath 跨平台：
// Linux 读 /proc/self/exe，Windows 用 GetModuleFileName，macOS 取 .app/Contents）
static int res_file_exists(const char *p) {
    FILE *f = fopen(p, "rb");
    if (f) { fclose(f); return 1; }
    return 0;
}
static const char *resolve_res(const char *rel, char *buf, size_t n) {
    const char *base = SDL_GetBasePath();
    if (base) {
        snprintf(buf, n, "%s%s", base, rel);
        SDL_free((void *)base);
        if (res_file_exists(buf)) return buf;
    }
    snprintf(buf, n, "%s", rel); // 退回 cwd 相对路径（xmake run 走这里）
    return buf;
}

u32 MSDC_CMD_CACHE;
u32 MSDC_DATA_ADDR;
u8 is_uc_exited = 0;
u8 ATR_Count;
u32 lastSimIRQEnable;
u32 screenBufferSize = LCD_SCREEN_HEIGHT * 2 * LCD_SCREEN_HEIGHT;
u8 ucs2Tmp[128] = {0}; // utf16-le转utf-8 缓存空间

u8 uartBuffer[1024];
u8 uartBufferNum = 0;
socketHandle *sh1;

struct uc_context *callback_context;

struct uc_context *timer_isr_context;

FILE *SD_File_Handle;
FILE *FLASH_File_Handle;

static pthread_mutex_t vm_event_queue_mutex; // 线程锁

u32 render_time;
u32 last_timer_interrupt_time;
u32 last_rtc_interrupt_time;
u32 last_sim_interrupt_time;
u32 last_gpt_interrupt_time;
u32 currentTime;

u32 lastCmdFlushTime;
u32 lastPcPrintTime;
vm_event VmEventHandleList[256];
vm_event *firstEvent;
u32 VmEventPtr = 0;
bool VmEventMutex;
static SDL_Window *window;
static SDL_Keycode isKeyDown = SDLK_UNKNOWN;
static bool isMouseDown = false;
static pthread_t emu_thread;
static pthread_t screen_render_thread;
int debugType = 0;
u8 globalSprintfBuff[256] = {0};
u8 sprintfBuff[256] = {0};
u8 currentProgramDir[256] = {0};

int simulateKey = -1;
int simulatePress = -1;
u32 kalSprintfBuffPtr;

// 跨线程帧同步：用递增计数器替代 0/1 翻转标志。
// emu线程每次帧传输递增，render线程记录上次渲染值，不同则渲染。
// 计数器只增不减，避免 0/1 翻转在跨线程可见性上的竞态。
// 用 __atomic 操作保证跨线程可见性（volatile 在某些编译/优化下仍可能被缓存）。
u32 lcdUpdateSeq = 0;
u32 size_32mb = 1024 * 1024 * 32;
u32 size_16mb = 1024 * 1024 * 16;
u32 size_8mb = 1024 * 1024 * 8;
u32 size_4mb = 1024 * 1024 * 4;
u32 size_1mb = 1024 * 1024;
u32 size_2kb = 1024 * 2;
u8 *dataCachePtr;

int irq_nested_count;
u32 *isrStackPtr;
u32 isrStackList[10][17];
u32 stackCallback[17];
bool stackCallbackValid = false; // 标记 stackCallback 是否保存了有效上下文

u8 *ROM_MEMPOOL;
u8 *RAM_MEMPOOL;
u8 *RAM40_POOL;
u8 *RAMF0_POOL;

// 最多四层
u32 LCD_Layer_Address[4];

volatile u32 IRQ_MASK_SET_L_Data;

struct SerialFlash_Control {
  u8 SR_REG[3];
  u8 cmd;
  u32 address;
  u8 cmdRev; // 1 = 命令已接收
  u32 sendDataCount;
  u32 readDataCount;
  // 原 cacheData[64] 容量不足：SFI GPRAM 数据区可达 0x810a0800+256=0x810a0900，
  // 4字节对齐写入时索引最大到 64，越界写入破坏了相邻全局变量
  // IRQ_MASK_SET_L_Data（中断屏蔽影子），导致 timer 中断被意外关闭、
  // 调度器停摆、固件无法进入 LCD 渲染 -> 白屏。扩容并加边界检查。
  u32 cacheData[128];
};

struct SerialFlash_Control SF_C_Frame;

/**
key_pad_comm_def->keypad[72]解释index=17表示开机按钮
假如key_pad[2] = 0x3d；kbd_map_temp_reg=0x3d，值匹配，就是按下按键2
另外keypad中0-16对应kbd_map_temp_reg中低16位
另外keypad中17-32对应kbd_map_temp_reg中高16位
另外keypad中33-48对应kbd_map_temp_reg1中低16位
另外keypad中49-72对应kbd_map_temp_reg1中高16位
*/
u8 keypaddef[77] = {
    /*keypad*/
    0x12, 0x49, 0x0F, 0x1A, 0x15, 0xFE, 0xFE, 0xFE, 0x17, 0x10, 0x03, 0x02,
    0x01, 0x11, 0xFE, 0xFE, 0xFE, 0x17, 0x1B, 0x06, 0x05, 0x04, 0x0E, 0xFE,
    0xFE, 0xFE, 0x17, 0x7B, 0x09, 0x08, 0x07, 0x14, 0xFE, 0xFE, 0xFE, 0x17,
    0x7C, 0x0B, 0x00, 0x0A, 0x16, 0xFE, 0xFE, 0xFE, 0x17, 0xFE, 0xFE, 0xFE,
    0xFE, 0xFE, 0xFE, 0xFE, 0xFE, 0x17, 0xFE, 0xFE, 0xFE, 0xFE, 0xFE, 0xFE,
    0xFE, 0xFE, 0x17, 0xFE, 0xFE, 0xFE, 0xFE, 0xFE, 0xFE, 0xFE, 0xFE, 0x17,
    /* period */
    0xC4, 0x09, 0x00, 0x00,
    /* power_key_index */
    0x17};

int utf16_len(char *utf16) {
  int len = 0;
  while (*utf16++ != 0)
    len++;
  return len;
}

int ucs2_to_utf8(const unsigned char *in, int ilen, unsigned char *out,
                 int olen) {
  int length = 0;
  if (!out)
    return length;
  char *start = NULL;
  char *pout = out;
  for (start = in; start != NULL && start < in + ilen - 1; start += 2) {
    unsigned short ucs2_code = *(unsigned short *)start;
    if (0x0080 > ucs2_code) {
      /* 1 byte UTF-8 Character.*/
      if (length + 1 > olen)
        return -1;

      *pout = (char)*start;
      length++;
      pout++;
    } else if (0x0800 > ucs2_code) {
      /*2 bytes UTF-8 Character.*/
      if (length + 2 > olen)
        return -1;
      *pout = ((char)(ucs2_code >> 6)) | 0xc0;
      *(pout + 1) = ((char)(ucs2_code & 0x003F)) | 0x80;
      length += 2;
      pout += 2;
    } else {
      /* 3 bytes UTF-8 Character .*/
      if (length + 3 > olen)
        return -1;

      *pout = ((char)(ucs2_code >> 12)) | 0xE0;
      *(pout + 1) = ((char)((ucs2_code & 0x0FC0) >> 6)) | 0x80;
      *(pout + 2) = ((char)(ucs2_code & 0x003F)) | 0x80;
      length += 3;
      pout += 3;
    }
  }

  return length;
}

void keyEvent(int type, int key) {
  // printf("keyboard(%x)\n", key);
  if (key >= 0x30 && key <= 0x39) { // 数字键盘1-9
    simulateKey = key - 0x30;
  } else if (key == 0x77) // w
  {
    simulateKey = 14;     // 上
  } else if (key == 0x73) // s
  {
    simulateKey = 15;     // 下
  } else if (key == 0x61) // a
  {
    simulateKey = 16;     // 左
  } else if (key == 0x64) // d
  {
    simulateKey = 17; // 右
  }

  else if (key == 0x66) // f
  {
    simulateKey = 18;     // OK
  } else if (key == 0x71) // q
  {
    simulateKey = 20;     // 左软
  } else if (key == 0x65) // e
  {
    simulateKey = 21;     // 右软
  } else if (key == 0x7a) // z
  {
    simulateKey = 22;     // 拨号
  } else if (key == 0x63) // c
  {
    simulateKey = 23; // 挂机
  }

  else if (key == 0x6e) // n
  {
    simulateKey = 10;     // *
  } else if (key == 0x6d) // m
  {
    simulateKey = 11; // #
  }
  simulatePress = type == 4 ? 1 : 0;
  EnqueueVMEvent(VM_EVENT_KEYBOARD, simulateKey, simulatePress);
}

void mouseEvent(int type, int data0, int data1) {
  //    uc_mem_read(MTK,0x4000AD38, &changeTmp, 4);
  //    uc_mem_read(MTK,0x4000AD30, &changeTmp1, 4);
  //    printf("[SDL](TMD_STATE:%x,TMD_Time_Slice:%x)\n", changeTmp,
  //    changeTmp1);
  /*
      if (!hasISR)
      {
          isrStack[0] = 0xF01D283C;
          isrStack[1] = 1;
          isrStack[2] = 0;
          isrStack[4] = 0;
          ISR_Start_Address = 0x823f7b7;
          ISR_End_Address = 0x823F7D8;
          requireSetIsrStack = true;
          hasISR = true;
      }
      */
  // Update_RTC_Time();
  uc_mem_read(MTK, 0x4000ad10, &changeTmp1, 4);
  uc_mem_read(MTK, changeTmp1, &changeTmp2, 4);
  uc_mem_read(MTK, changeTmp1 + 20, &changeTmp1, 4);
  printf("AC_TM_L(%x)(%x)(%x)\n", changeTmp1, changeTmp2, changeTmp3);
  uc_mem_read(MTK, 0x4000ad28, &changeTmp2, 4);
  uc_mem_read(MTK, 0x4000ad2c, &changeTmp3, 4);
  printf("TMD_Timer_State(%x),TMD_Timer(%x)\n", changeTmp3, changeTmp2);
  debugType = 10;
  dumpCpuInfo();
}

// 更新RTC时钟寄存器
void Update_RTC_Time() {
  time_t now = time(NULL);
  struct tm *local_time = localtime(&now);

  uc_mem_read(MTK, 0x810b0000, &changeTmp1, 4);
  if (changeTmp1 != 2) {
    changeTmp1 = 2; // 2表示计数器中断 1表示闹钟中断
    uc_mem_write(MTK, RTC_IRQ_STATUS, &changeTmp1, 4);
    changeTmp1 = 0; // 只有秒=0时才会触发更新
  } else {
    changeTmp1 = local_time->tm_sec; // 只有秒=0时才会触发更新
  }
  uc_mem_write(MTK, 0x810b0014, &changeTmp1, 4); // 秒
  changeTmp1 = local_time->tm_min;
  uc_mem_write(MTK, 0x810b0018, &changeTmp1, 4); // 分
  changeTmp1 = local_time->tm_hour;
  uc_mem_write(MTK, 0x810B001C, &changeTmp1, 4); // 时
  changeTmp1 = local_time->tm_mday;
  uc_mem_write(MTK, 0x810b0020, &changeTmp1, 4); // 日
  changeTmp1 = local_time->tm_wday;
  uc_mem_write(MTK, 0x810b0024, &changeTmp1, 4); // 星期
  changeTmp1 = local_time->tm_mon;
  uc_mem_write(MTK, 0x810b0028, &changeTmp1, 4); // 月
  changeTmp1 =
      local_time->tm_year - 100; // 手机系统时间是从2000年开始， 时间修正
  uc_mem_write(MTK, 0x810b002c, &changeTmp1, 4); // 年
}

void loop() {
  SDL_Event ev;
  bool isLoop = true;
  while (isLoop) {
    while (SDL_WaitEvent(&ev)) {
      if (ev.type == SDL_QUIT) {
        isLoop = false;
        break;
      }
      switch (ev.type) {
      case SDL_KEYDOWN:
        if (isKeyDown == SDLK_UNKNOWN) {
          isKeyDown = ev.key.keysym.sym;
          keyEvent(MR_KEY_PRESS, ev.key.keysym.sym);
        }
        break;
      case SDL_KEYUP:
        if (isKeyDown == ev.key.keysym.sym) {
          isKeyDown = SDLK_UNKNOWN;
          keyEvent(MR_KEY_RELEASE, ev.key.keysym.sym);
        }
        break;
      case SDL_MOUSEMOTION:
        if (isMouseDown) {
          mouseEvent(MR_MOUSE_MOVE, ev.motion.x, ev.motion.y);
        }
        break;
      case SDL_MOUSEBUTTONDOWN:
        isMouseDown = true;
        mouseEvent(MR_MOUSE_DOWN, ev.motion.x, ev.motion.y);
        break;
      case SDL_MOUSEBUTTONUP:
        isMouseDown = false;
        mouseEvent(MR_MOUSE_UP, ev.motion.x, ev.motion.y);
        break;
      }
    }
  }
}

/**
 * 读取文件
 * 读取完成后需要释放
 */
u8 *readFile(const char *filename, u32 *size) {
  FILE *file;
  u8 *tmp;
  long file_size;
  u8 flag;
  // 打开文件 a.txt
  file = fopen(filename, "rb");
  if (file == NULL) {
    printf("Failed to open file:%s\n", filename);
    return NULL;
  }

  // 移动文件指针到文件末尾，获取文件大小
  fseek(file, 0, SEEK_END);
  file_size = ftell(file);
  *size = file_size;
  rewind(file);
  // 为 tmp 分配内存
  tmp = (u8 *)malloc(file_size * sizeof(u8));
  if (tmp == NULL) {
    printf("Failed to allocate memory");
    fclose(file);
    return NULL;
  }

  // 读取文件内容到 tmp 中
  size_t result = fread(tmp, 1, file_size, file);
  if (result != file_size) {
    printf("Failed to read file");
    free(tmp);
    fclose(file);
    return NULL;
  }
  fclose(file);
  return tmp;
}

int writeFile(const char *filename, void *buff, u32 size) {
  FILE *file;
  u8 *tmp;
  u8 flag;
  // 打开文件 a.txt
  file = fopen(filename, "w");
  if (file == NULL) {
    fclose(file);
    return 0;
  }
  // 移动文件指针到文件末尾，获取文件大小
  fseek(file, 0, SEEK_SET);
  // 读取文件内容到 tmp 中
  size_t result = fwrite(buff, 1, size, file);
  if (result != size) {
    printf("Failed to write file\n");
  }
  fclose(file);
  return result;
}

u8 *readSDFile(u32 startPos, u32 size) {
  u8 *tmp;
  u8 flag;
  if (SD_File_Handle == NULL) {
    return NULL;
  }
  // 为 tmp 分配内存
  tmp = (u8 *)malloc(size);
  if (tmp == NULL) {
    printf("申请文件内存失败");
    return NULL;
  }
  if (fseek(SD_File_Handle, startPos, SEEK_SET) > 0) {
    printf("移动文件指针失败");
    return NULL;
  }
  // 读取文件内容到 tmp 中
  size_t result = fread(tmp, 1, size, SD_File_Handle);
  if (result != size) {
    printf("读取SD卡文件失败\n");
    free(tmp);
    return NULL;
  }
  return tmp;
}

bool writeSDFile(u8 *Buffer, u32 startPos, u32 size) {
  u8 flag;
  if (SD_File_Handle == NULL) {
    return false;
  }
  if (fseek(SD_File_Handle, startPos, SEEK_SET) > 0) {
    printf("移动文件指针失败\n");
    return false;
  }
  size_t result = fwrite(Buffer, 1, size, SD_File_Handle);
  if (result != size) {
    printf("写入文件失败\n");
    return false;
  }
  return true;
}

void *readFlashFile(u32 startPos, u32 size) {
  u8 *tmp;
  u8 flag;
  if (FLASH_File_Handle == NULL) {
    return NULL;
  }
  // 为 tmp 分配内存
  tmp = (u8 *)malloc(size);
  if (tmp == NULL) {
    printf("申请文件内存失败");
    return NULL;
  }
  if (fseek(FLASH_File_Handle, startPos, SEEK_SET) > 0) {
    printf("移动文件指针失败");
    return NULL;
  }
  // 读取文件内容到 tmp 中
  size_t result = fread(tmp, 1, size, SD_File_Handle);
  if (result != size) {
    printf("读取Flash文件失败\n");
    free(tmp);
    return NULL;
  }
  return tmp;
}

bool writeFlashFile(u8 *Buffer, u32 startPos, u32 size) {
  u8 flag;
  if (FLASH_File_Handle == NULL) {
    return false;
  }
  if (fseek(FLASH_File_Handle, startPos, SEEK_SET) > 0) {
    printf("移动文件指针失败\n");
    return false;
  }
  size_t result = fwrite(Buffer, 1, size, FLASH_File_Handle);
  if (result != size) {
    printf("写入文件失败\n");
    return false;
  }
  return true;
}
void dumpMemoryToFile(char *filename, u32 virt_addr, int size) {
  char *p = getRealMemPtr(virt_addr);
  writeFile(filename, p, size);
}
/**
 * 初始化模拟CPU引擎与内存
 *
 */
void initMtkSimalator() {
  uc_err err;
  uc_hook trace;
  err = uc_open(UC_ARCH_ARM, UC_MODE_ARM, &MTK);
  if (err) {
    printf("Failed on uc_open() with error returned: %u (%s)\n", err,
           uc_strerror(err));
    return;
  }

  ROM_MEMPOOL = malloc(size_16mb);
  RAM_MEMPOOL = malloc(size_8mb);
  // 映射寄存器
  err =
      uc_mem_map_ptr(MTK, 0x80000000, size_8mb, UC_PROT_ALL, malloc(size_8mb));
  // GPIO_BASE_ADDRESS
  err =
      uc_mem_map_ptr(MTK, 0x81000000, size_1mb, UC_PROT_ALL, malloc(size_1mb));
  err = uc_mem_map_ptr(MTK, TMDA_BASE, size_4mb, UC_PROT_ALL, malloc(size_4mb));
  err =
      uc_mem_map_ptr(MTK, 0x83000000, size_1mb, UC_PROT_ALL, malloc(size_1mb));
  err =
      uc_mem_map_ptr(MTK, 0x84000000, size_1mb, UC_PROT_ALL, malloc(size_1mb));
  err =
      uc_mem_map_ptr(MTK, 0x85000000, size_1mb, UC_PROT_ALL, malloc(size_1mb));
  // 未知 分区
  err =
      uc_mem_map_ptr(MTK, 0x70000000, size_1mb, UC_PROT_ALL, malloc(size_1mb));
  err =
      uc_mem_map_ptr(MTK, 0x78000000, size_1mb, UC_PROT_ALL, malloc(size_1mb));
  err =
      uc_mem_map_ptr(MTK, 0x90000000, size_1mb, UC_PROT_ALL, malloc(size_1mb));
  err =
      uc_mem_map_ptr(MTK, 0xA0000000, size_1mb, UC_PROT_ALL, malloc(size_1mb));
  err =
      uc_mem_map_ptr(MTK, 0xA1000000, size_1mb, UC_PROT_ALL, malloc(size_1mb));
  err =
      uc_mem_map_ptr(MTK, 0xA2000000, size_4mb, UC_PROT_ALL, malloc(size_4mb));
  err =
      uc_mem_map_ptr(MTK, 0xA3000000, size_4mb, UC_PROT_ALL, malloc(size_4mb));
  // err = uc_mem_map_ptr(MTK, 0xE5900000, size_4mb, UC_PROT_ALL,
  // malloc(size_4mb));
  RAMF0_POOL = malloc(size_8mb);
  err = uc_mem_map_ptr(MTK, 0xF0000000, size_8mb, UC_PROT_ALL, RAMF0_POOL);
  err =
      uc_mem_map_ptr(MTK, 0x01FFF000, size_1mb, UC_PROT_ALL, malloc(size_1mb));
  // 映射ROM
  err = uc_mem_map_ptr(MTK, 0x08000000, size_16mb, UC_PROT_ALL, ROM_MEMPOOL);
  // 中断栈
  err = uc_mem_map_ptr(MTK, CPU_ISR_CB_ADDRESS, size_1mb, UC_PROT_ALL,
                       malloc(size_1mb));

  if (err) {
    printf("Failed mem  Rom map: %u (%s)\n", err, uc_strerror(err));
    return;
  }
  // 映射RAM
  err = uc_mem_map_ptr(MTK, 0, size_8mb, UC_PROT_ALL, RAM_MEMPOOL);

  // 映射外部INIT_SRAM
  RAM40_POOL = malloc(size_8mb);
  err = uc_mem_map_ptr(MTK, 0x40000000, size_8mb, UC_PROT_ALL, RAM40_POOL);
  if (err) {
    printf("Failed mem map: %u (%s)\n", err, uc_strerror(err));
    return;
  }
  // hook kal_fatal_error_handler
  // err = uc_hook_add(uc, &trace, UC_HOOK_CODE, hookCodeCallBack, 0, 0,
  // 0xFFFFFFFF); 中断
  err = uc_hook_add(MTK, &trace, UC_HOOK_BLOCK, hookBlockCallBack,
                    (void *)(uintptr_t)4, CPU_ISR_CB_ADDRESS,
                    CPU_ISR_CB_ADDRESS + 4);
  // 回调
  err = uc_hook_add(MTK, &trace, UC_HOOK_BLOCK, hookBlockCallBack,
                    (void *)(uintptr_t)5, CPU_ISR_CB_ADDRESS + 8,
                    CPU_ISR_CB_ADDRESS + 12);
  err = uc_hook_add(MTK, &trace, UC_HOOK_BLOCK, hookBlockCallBack,
                    (void *)(uintptr_t)7, 0x4000801E, 0x4000801F);
  err = uc_hook_add(MTK, &trace, UC_HOOK_BLOCK, hookBlockCallBack,
                    (void *)(uintptr_t)8, 0, 0xffffffff);

  err = uc_hook_add(MTK, &trace, UC_HOOK_CODE, hookCodeCallBack,
                    (void *)(uintptr_t)0, 0x08000000, 0x09000000);

  err = uc_hook_add(MTK, &trace, UC_HOOK_MEM_READ, hookRamCallBack,
                    (void *)(uintptr_t)0, 0x80000000, 0xA2000000);

  err = uc_hook_add(MTK, &trace, UC_HOOK_MEM_READ, hookRamCallBack,
                    (void *)(uintptr_t)0, 0x5f288, 0x5f888);

  err = uc_hook_add(MTK, &trace, UC_HOOK_MEM_WRITE, hookRamCallBack,
                    (void *)(uintptr_t)1, 0x78000000, 0x78f00000);
  err = uc_hook_add(MTK, &trace, UC_HOOK_MEM_WRITE, hookRamCallBack,
                    (void *)(uintptr_t)1, 0x80000000, 0x81ffffff);
  err = uc_hook_add(MTK, &trace, UC_HOOK_MEM_WRITE, hookRamCallBack,
                    (void *)(uintptr_t)1, 0x90000000, 0x91000000);
  err = uc_hook_add(MTK, &trace, UC_HOOK_MEM_WRITE, hookRamCallBack,
                    (void *)(uintptr_t)1, 0xf0000000, 0xf2000000);

  if (err != UC_ERR_OK) {
    printf("add hook err %u (%s)\n", err, uc_strerror(err));
    return;
  }
  /*
  err = uc_hook_add(uc, &trace, UC_HOOK_MEM_READ_UNMAPPED, hookRamCallBack, 2,
  0, 0xFFFFFFFF); err = uc_hook_add(uc, &trace, UC_HOOK_MEM_WRITE_UNMAPPED,
  hookRamCallBack, 3, 0, 0xFFFFFFFF); err = uc_hook_add(uc, &trace,
  UC_HOOK_MEM_FETCH_UNMAPPED, hookRamCallBack, 4, 0, 0xFFFFFFFF);
  */

  // 自动映射未映射的内存区域，避免固件访问未映射地址时崩溃
  err = uc_hook_add(MTK, &trace,
                    UC_HOOK_MEM_READ_UNMAPPED | UC_HOOK_MEM_WRITE_UNMAPPED,
                    hookUnmappedMem, NULL, 1, 0);
  err = uc_hook_add(MTK, &trace, UC_HOOK_MEM_FETCH_UNMAPPED, hookUnmappedMem,
                    NULL, 1, 0);

  if (err != UC_ERR_OK) {
    printf("add hook err %u (%s)\n", err, uc_strerror(err));
    return;
  }
}

void dumpCpuInfo() {
  u32 r0 = 0;
  u32 r1 = 0;
  u32 r2 = 0;
  u32 r3 = 0;
  u32 r4 = 0;
  u32 msp = 0;
  u32 pc = 0;
  u32 lr = 0;
  u32 cpsr = 0;
  uc_reg_read(MTK, UC_ARM_REG_PC, &pc);
  uc_reg_read(MTK, UC_ARM_REG_SP, &msp);
  uc_reg_read(MTK, UC_ARM_REG_CPSR, &cpsr);
  uc_reg_read(MTK, UC_ARM_REG_LR, &lr);
  uc_reg_read(MTK, UC_ARM_REG_R0, &r0);
  uc_reg_read(MTK, UC_ARM_REG_R1, &r1);
  uc_reg_read(MTK, UC_ARM_REG_R2, &r2);
  uc_reg_read(MTK, UC_ARM_REG_R3, &r3);
  uc_reg_read(MTK, UC_ARM_REG_R4, &r4);
  printf("r0:%x r1:%x r2:%x r3:%x r4:%x r5:%x r6:%x r7:%x r8:%x r9:%x\n", r0,
         r1, r2, r3, r4);
  printf("msp:%x cpsr:%x(thumb:%x)(mode:%x) lr:%x pc:%x lastPc:%x irq_c(%x)\n",
         msp, cpsr, (cpsr & 0x20) > 0, cpsr & 0x1f, lr, pc, lastAddress,
         irq_nested_count);
  printf("sim_dev(rx_irq:%x)\n", vm_sim1_dev.irq_enable & 2);
  printf("------------\n");
}

void *RunArmProgram(void *startAddr) {
  // 初始化sim卡的atr响应数据
  // u8 atr_rsp[] = {0x3B, 0x9f, 0x96, 0x00, 0xFF, 0x91, 0x81, 0x71, 0xFE,
  // 0x55}; 模拟中国移动sim卡atr数据

  vm_sim1_dev.event = VM_EVENT_NONE;
  vm_sim1_dev.is_rst = 0;
  vm_sim1_dev.tx_buffer_index = 0;
  vm_sim1_dev.rx_buffer_index = 0;
  u32 startAddress = (u32)startAddr;
  uc_err p;
  // 启动前工作
  // changeTmp = 1;
  // uc_mem_write(MTK, SIM1_BASE, &changeTmp, 4);
  // 过寄存器检测
  changeTmp = 0x1234;
  uc_mem_write(MTK, 0xA10001D4, &changeTmp1, 4);
  changeTmp = 0x20;
  uc_mem_write(MTK, 0xf018cfe5, &changeTmp, 1);
  changeTmp = 2;
  uc_mem_write(MTK, 0x81060010, &changeTmp, 2);
  // 过方法sub_80017C0
  changeTmp = 2;
  uc_mem_write(MTK, 0x8200021C, &changeTmp, 4);
  changeTmp = 0x3FFFFFF << 16;
  uc_mem_write(MTK, 0x82000224, &changeTmp, 4);
  changeTmp = 660;
  uc_mem_write(MTK, 0x82000228, &changeTmp, 4);

  // 模拟按键开机启动
  SimulatePressKey(0x17, 1);
  changeTmp1 = 0x26409001; // 开启memory dump
  uc_mem_write(MTK, 0xF016AD20, &changeTmp1, 4);
  // SRAM开始的320字节(0x140)内存要保留，用于异常处理，异常处理代码在reset后从flash复制。
  // 跳过最开始的地址映射部分
  changeTmp = 3;
  uc_mem_write(MTK, 0x81000040, &changeTmp, 4);
  // 过sub_819E8EC方法
  u32 unk_data = 0x20;
  uc_mem_write(MTK, UART_LINE_STATUS_REG, &unk_data, 4);
  // 过sub_8000D9C方法
  unk_data = 25168;
  uc_mem_write(MTK, 0x80010008, &unk_data, 4);
  // 过sub_8703796方法
  unk_data = 2;
  uc_mem_write(MTK, 0x08000AD4, &unk_data, 2);
  // 还原Flash数据
  int flashDataSize = 0;
  // if (readFile("Rom\\flash.lock", &flashDataSize) && flashDataSize > 0)
  // {
  //    char *flashDataTmp = readFile(FLASH_IMG_PATH, &flashDataSize);
  //    uc_mem_write(MTK,0x8780000, flashDataTmp, size_4mb);
  // }
  p = uc_emu_start(MTK, startAddress, startAddress + 1, 0, 0);
  // p = uc_emu_start(MTK, 3, 8, 0, 0);

  if (p == UC_ERR_READ_UNMAPPED) {
    u32 pc_val = 0, fault_addr = 0;
    uc_reg_read(MTK, UC_ARM_REG_PC, &pc_val);
    printf("模拟错误：此处内存不可读 (pc=%x)\n", pc_val);
  } else if (p == UC_ERR_WRITE_UNMAPPED)
    printf("模拟错误：此处内存不可写\n");
  else if (p == UC_ERR_FETCH_UNMAPPED)
    printf("模拟错误：此处内存不可执行\n");
  else if (p != UC_ERR_OK)
    printf("模拟错误：(未处理)%s\n", uc_strerror(p));
  is_uc_exited = 1;
  dumpCpuInfo();
  return NULL;
}

void *ScreenRenderThread(void *arg) {
  (void)arg;
  // 初始化各定时器基准，避免首个中断在启动时立即触发
  // Linux 的 get_tick_ms() 返回自启动以来的墙钟毫秒（初值很大），而
  // Windows 的 clock() 从0开始，天然有缓冲
  currentTime = get_tick_ms();
  lastCmdFlushTime = currentTime + 100;
  last_timer_interrupt_time = currentTime + interruptPeroidms;
  last_rtc_interrupt_time = currentTime + 500;
  last_sim_interrupt_time = currentTime + interruptPeroidms;
  last_gpt_interrupt_time = currentTime + 1100;
  lastPcPrintTime = currentTime + 2000;
  while (1) {
    currentTime = get_tick_ms();
    renderGdiBufferToWindow();
    if (currentTime > lastCmdFlushTime) {
      lastCmdFlushTime = currentTime + 100;
      fflush(stdout);
    }
    /*
    if (currentTime > last_gpt_interrupt_time)
    {
        last_gpt_interrupt_time = currentTime + 1100;
        EnqueueVMEvent(VM_EVENT_GPT_IRQ, 0, 0);
    }*/
    if (currentTime > last_gpt_interrupt_time) {
      last_gpt_interrupt_time = currentTime + 1100;
      EnqueueVMEvent(VM_EVENT_GPT_IRQ, 0, 0);
    }
    if (currentTime > last_timer_interrupt_time) {
      last_timer_interrupt_time = currentTime + interruptPeroidms;
      EnqueueVMEvent(VM_EVENT_Timer_IRQ, 0, 0);
    }
    // 周期性打印PC以跟踪固件执行位置
    if (currentTime > lastPcPrintTime) {
      lastPcPrintTime = currentTime + 2000;
      u32 pc_val = 0, cpsr_val = 0;
      uc_reg_read(MTK, UC_ARM_REG_PC, &pc_val);
      uc_reg_read(MTK, UC_ARM_REG_CPSR, &cpsr_val);
      printf("[TRACE] pc=%x cpsr=%x nested=%d mask=%x\n", pc_val, cpsr_val,
             irq_nested_count, IRQ_MASK_SET_L_Data);
    }
    if (currentTime > last_rtc_interrupt_time) {
      last_rtc_interrupt_time = currentTime + 500;
      EnqueueVMEvent(VM_EVENT_RTC_IRQ, 0, 0);
    }
    if (currentTime > last_sim_interrupt_time) {
      last_sim_interrupt_time = currentTime + interruptPeroidms;
      // 注意：不再要求 irq_nested_count==0，因为固件在正常执行时IRQ禁用，
      // 只在中断处理程序内IRQ才启用。SIM中断需要在中断处理期间入队，
      // 由StartInterrupt在IRQ启用时实际投递。
      {
        if ((vm_sim1_dev.irq_enable & vm_sim1_dev.irq_channel) != 0 &&
            vm_sim1_dev.irq_start) // 允许对应通道中断
        {
          vm_sim1_dev.irq_start = false;
          EnqueueVMEvent(VM_EVENT_SIM_IRQ, vm_sim1_dev.irq_channel, 0);
        } else if ((vm_sim2_dev.irq_enable & vm_sim2_dev.irq_channel) != 0 &&
                   vm_sim2_dev.irq_start) // 允许对应通道中断
        {
          vm_sim2_dev.irq_start = false;
          EnqueueVMEvent(VM_EVENT_SIM_IRQ, vm_sim2_dev.irq_channel, 1);
        }
        // 开启SIM_DMA后进行命令处理，处理完成后进入t0_end中断
        else if (vm_dma_sim1_config.config_finish == 1) {
          vm_dma_sim1_config.config_finish = 0;
          if (vm_dma_sim1_config.direction ==
              DMA_DATA_RAM_TO_REG) // 设备向SIM卡写入命令
          {
            EnqueueVMEvent(VM_EVENT_SIM_T0_TX_END, 0, 0);
          } else { // SIM卡向设备写入数据
            EnqueueVMEvent(VM_EVENT_SIM_T0_RX_END, 0, 0);
          }
        } else if (vm_dma_sim2_config.config_finish == 1) {
          vm_dma_sim2_config.config_finish = 0;
          if (vm_dma_sim2_config.direction ==
              DMA_DATA_RAM_TO_REG) // 设备向SIM卡写入命令
          {
            EnqueueVMEvent(VM_EVENT_SIM_T0_TX_END, 1, 0);
          } else { // SIM卡向设备写入数据
            EnqueueVMEvent(VM_EVENT_SIM_T0_RX_END, 1, 0);
          }
        }
      }
    }
    SDL_Delay(1);
  }
}

int main(int argc, char *args[]) {
#ifdef _WIN32
  SetConsoleOutputCP(CP_UTF8); // Windows 控制台输出 UTF-8（SDL 无对应 API，仅此一处平台代码）
#endif

  if (SDL_Init(SDL_INIT_VIDEO | SDL_INIT_TIMER) < 0) {
    printf("SDL could not initialize! SDL_Error: %s\n", SDL_GetError());
    return -1;
  }
  window = SDL_CreateWindow("IHD316(MTK6252) Simulator", SDL_WINDOWPOS_CENTERED,
                            SDL_WINDOWPOS_CENTERED, LCD_SCREEN_WIDTH,
                            LCD_SCREEN_HEIGHT, SDL_WINDOW_OPENGL);
  if (window == NULL) {
    printf("Window could not be created! SDL_Error: %s\n", SDL_GetError());
    return -1;
  }
  firstEvent = &VmEventHandleList[0];
  pthread_mutex_init(&vm_event_queue_mutex, NULL);
  initMtkSimalator();

  if (MTK != NULL) {
    u32 size = 0;
    u8 *tmp = 0;
    char res_buf[1024];

    tmp = readFile(resolve_res(ROM_PROGRAM_BIN, res_buf, sizeof(res_buf)), &size);
    uc_mem_write(MTK, 0x08000000, tmp, size);
    free(tmp);
    uc_context_alloc(MTK, &callback_context);
    uc_context_alloc(MTK, &timer_isr_context);

    SD_File_Handle = fopen(resolve_res(SD_CARD_IMG_PATH, res_buf, sizeof(res_buf)), "r+b");
    if (SD_File_Handle == NULL) {
      SD_File_Handle = fopen(resolve_res(SD_CARD_IMG_PATH, res_buf, sizeof(res_buf)), "r");
      printf("SD卡镜像文件已被占用，尝试只读方式打开");
      if (SD_File_Handle == NULL)
        printf("没有SD卡镜像文件，跳过加载");
    }
    /*
FLASH_File_Handle = fopen(FLASH_IMG_PATH, "r+b");
if (FLASH_File_Handle == NULL)
    printf("没有Flash数据文件，跳过加载");
else
{
    u8 *tmp2 = readFlashFile(0, 1);
    if (*tmp2 == 0)
    { // 如果没有初始化，从rom中读取一次数据
        u8 *tmp3 = malloc(size_1mb);
        uc_mem_read(MTK,0x8780000, tmp3, size_1mb);
        writeFlashFile(tmp3, 0, size_1mb);
        free(tmp3);
    }
    else
    {
        // 读取数据到缓存
        u8 *tmp = readFlashFile(0, size_1mb);
        uc_mem_write(MTK,0x8780000, tmp, size_1mb);
        free(tmp);
    }
    free(tmp2);
}*/
    // 禁用缓冲自动刷新
    setvbuf(stdout, NULL, _IOFBF, 10240); // 设置缓冲区大小为 10k 字节
    // 启动emu线程
    pthread_create(&emu_thread, NULL, RunArmProgram,
                   (void *)(uintptr_t)0x8000000);
    pthread_create(&screen_render_thread, NULL, ScreenRenderThread, NULL);
    printf("Unicorn Engine 初始化成功！！\n");
  }
  loop();
  if (SD_File_Handle != NULL)
    fclose(SD_File_Handle);
  if (FLASH_File_Handle != NULL)
    fclose(FLASH_File_Handle);
  return 0;
}
u16 screenBuffer[LCD_SCREEN_WIDTH * LCD_SCREEN_HEIGHT];
void renderGdiBufferToWindow() {
  // 获取窗口的表面
  SDL_Surface *screenSurface = SDL_GetWindowSurface(window);
  // 帧同步：计数器变化才渲染（替代原 0/1 翻转标志，避免跨线程可见性竞态）
  static u32 lastRenderedSeq = 0;
  static int __addr_logged = 0;
  u32 curSeq = __atomic_load_n(&lcdUpdateSeq, __ATOMIC_SEQ_CST);
  if (!__addr_logged) {
    __addr_logged = 1;
    printf("[LCD-ADDR] render thread: &lcdUpdateSeq=%p val=%u &Layer0=%p\n",
           (void *)&lcdUpdateSeq, curSeq, (void *)&LCD_Layer_Address[0]);
  }
  if (curSeq == lastRenderedSeq) {
    return;
  }
  lastRenderedSeq = curSeq;
  u8 *buffPtr;
  u8 *realPtr;
  u8 li;
  u32 pz = 0;
  u16 color;
  u8 r;
  u8 g;
  u8 b;
  {
    static u32 __render_seq = 0;
    u32 seq = __render_seq++;
    for (li = 0; li < 4; li++) {
      pz = LCD_Layer_Address[li];
      if (pz > 0) {
        uc_err rde = uc_mem_read(MTK, pz, screenBuffer,
                                 LCD_SCREEN_WIDTH * LCD_SCREEN_HEIGHT * 2);
        // 诊断：前20帧每帧统计内容，之后每500帧一次
        if (seq < 20 || (seq % 500) == 0) {
          u32 nonblank = 0;
          u32 nontrans = 0;
          for (u32 k = 0; k < LCD_SCREEN_WIDTH * LCD_SCREEN_HEIGHT; k++) {
            u16 c = screenBuffer[k];
            if (c != 0x1f && c != 0)
              nonblank++;
            if (c != 0x1f)
              nontrans++;
          }
          printf("[LCD-RENDER] seq=%u layer%d src=%x rd=%d nonblank=%u "
                 "nontrans=%u first=%x\n",
                 seq, li, pz, rde, nonblank, nontrans, screenBuffer[0]);
        }
        for (u16 i = 0; i < LCD_SCREEN_HEIGHT; i++) {
          for (u16 j = 0; j < LCD_SCREEN_WIDTH; j++) {
            pz = (j + i * LCD_SCREEN_WIDTH);
            color = *((u16 *)screenBuffer + pz);
            // 不是透明的，覆盖上个图层颜色
            if (color != 0x1f)
              *((Uint32 *)screenSurface->pixels + pz) =
                  SDL_MapRGB(screenSurface->format, PIXEL565R(color),
                             PIXEL565G(color), PIXEL565B(color));
          }
        }
      }
    }

    // 更新窗口
    SDL_UpdateWindowSurface(window);
  }
}

void EnqueueVMEvent(u32 event, u32 r0, u32 r1) {
  if (is_uc_exited == 1)
    return;
  pthread_mutex_lock(&vm_event_queue_mutex);
  if (VmEventPtr < 256) {
    vm_event *evt = &VmEventHandleList[VmEventPtr++];
    evt->event = event;
    evt->r0 = r0;
    evt->r1 = r1;
  }
  pthread_mutex_unlock(&vm_event_queue_mutex);
}

vm_event *DequeueVMEvent() {
  vm_event *evt = 0;
  // todo 此处没有等待锁，所以要做失败判断
  pthread_mutex_lock(&vm_event_queue_mutex);
  if (VmEventPtr > 0) {
    evt = firstEvent;
    --VmEventPtr;
    for (u32 i = 0; i < VmEventPtr; i++) {
      VmEventHandleList[i] = VmEventHandleList[i + 1];
    }
  }
  pthread_mutex_unlock(&vm_event_queue_mutex);
  return evt;
}

void hookBlockCallBack(uc_engine *uc, uint64_t address, uint32_t size,
                       void *user_data) {
  vm_event *vmEvent;
  switch ((u32)user_data) {
  case 4: // 中断恢复（哨兵地址 0x50000000~0x50000004）
    if (irq_nested_count > 0) {
      RestoreCpuContext(isrStackList[--irq_nested_count]);
    }
    break;
  case 5: // 回调恢复
    if (stackCallbackValid) {
      stackCallbackValid = false;
      RestoreCpuContext(stackCallback);
    }
    break;
  case 7:
    // 过方法sub_87035D4 (0x4000801E)
    changeTmp = 1;
    uc_reg_write(MTK, UC_ARM_REG_R0, &changeTmp);
    break;
  case 8: // 各种事件处理
    if (VmEventPtr > 0) {
      vmEvent = DequeueVMEvent();
      if (vmEvent != 0) {
        switch (vmEvent->event) {
        case VM_EVENT_KEYBOARD:
          // 按键中断
          if (StartInterrupt(8, address))
            SimulatePressKey(vmEvent->r0, vmEvent->r1);
          else // 如果处理失败，重新入队
            EnqueueVMEvent(vmEvent->event, vmEvent->r0, vmEvent->r1);
          break;
        case VM_EVENT_SIM_IRQ:
          // 进入usim中断
          changeTmp1 = vmEvent->r0;
          if (vmEvent->r1 == 0) {
            uc_mem_write(MTK, SIM1_IRQ_STATUS, &changeTmp1, 4); // 卡一
            if (!StartInterrupt(5, address)) {
              EnqueueVMEvent(vmEvent->event, vmEvent->r0, vmEvent->r1);
            }
          }
          if (vmEvent->r1 == 1) {
            uc_mem_write(MTK, SIM2_IRQ_STATUS, &changeTmp1, 4); // 卡二
            if (!StartInterrupt(28, address)) {
              EnqueueVMEvent(vmEvent->event, vmEvent->r0, vmEvent->r1);
            }
          }
          break;
        case VM_EVENT_SIM_T0_TX_END:
          if (vmEvent->r0 == 0) {
            handle_sim_tx_cmd(&vm_sim1_dev, vmEvent->r0,
                              vm_dma_sim1_config.transfer_count,
                              vm_dma_sim1_config.data_addr);
          } else if (vmEvent->r0 == 1) {
            handle_sim_tx_cmd(&vm_sim2_dev, vmEvent->r0,
                              vm_dma_sim2_config.transfer_count,
                              vm_dma_sim2_config.data_addr);
          }
          break;
        case VM_EVENT_SIM_T0_RX_END:
          if (vmEvent->r0 == 0) {
            handle_sim_rx_cmd(&vm_sim1_dev, vmEvent->r0,
                              vm_dma_sim1_config.transfer_count,
                              vm_dma_sim1_config.data_addr);
          } else if (vmEvent->r0 == 1) {
            handle_sim_rx_cmd(&vm_sim2_dev, vmEvent->r0,
                              vm_dma_sim2_config.transfer_count,
                              vm_dma_sim2_config.data_addr);
          }
          break;
        case VM_EVENT_DMA_IRQ:
          if (!StartInterrupt(6, address)) {
            EnqueueVMEvent(vmEvent->event, vmEvent->r0, vmEvent->r1);
          }
          break;
        case VM_EVENT_MSDC_IRQ:
          /*
          // todo 进入中断可以过多数据块读写的等待响应，但结果不正确
          changeTmp1 = 2;
          uc_mem_write(MTK, 0x810e0008, &changeTmp1, 4);
          changeTmp1 = 0;
          uc_mem_write(MTK, 0x810e0010, &changeTmp1, 4);
          if (!StartInterrupt(0xd, address))
          {
              EnqueueVMEvent(vmEvent->event, vmEvent->r0, vmEvent->r1);
          }*/
          break;
        case VM_EVENT_GPT_IRQ:
          // GPT中断
          StartInterrupt(10, address);
          break;
        case VM_EVENT_RTC_IRQ:
          Update_RTC_Time();
          StartInterrupt(14, address);
          break;
        case VM_EVENT_Timer_IRQ:
          // 定时中断2号中断线 (MTK6252 STC系统滴答定时器=IRQ2)
          StartInterrupt(2, address);
          break;
        default:
          break;
        }
      }
    }
    break;
  }
}

// 处理未映射内存访问：自动映射1MB对齐的区域并返回true让模拟继续
bool hookUnmappedMem(uc_engine *uc, uc_mem_type type, uint64_t address,
                     int size, int64_t value, void *user_data) {
  (void)user_data;
  (void)value;
  u32 page_addr = address & ~0xFFFFF; // 1MB对齐
  uc_err e = uc_mem_map(uc, page_addr, size_1mb, UC_PROT_ALL);
  if (e == UC_ERR_OK) {
    printf("[MAP] auto-mapped 1MB at %x (type=%d addr=%x size=%d)\n", page_addr,
           type, (u32)address, size);
  } else {
    printf("[MAP] failed to map %x: %s\n", page_addr, uc_strerror(e));
  }
  return true;
}

void hookRamCallBack(uc_engine *uc, uc_mem_type type, uint64_t address,
                     uint32_t size, int64_t value, u32 data) {
  // GPT定时器寄存器读取处理：模拟计数器递增
  if (data == 0 && address >= 0x81060000 && address <= 0x81060020) {
    if (address == 0x81060008) {
      // GPT计数器：返回递增值（基于系统时间）
      changeTmp1 = get_tick_ms() * 13; // GPT时钟约13MHz
      uc_mem_write(MTK, 0x81060008, &changeTmp1, 4);
    } else if (address == 0x81060000) {
      // GPT控制寄存器：bit0=EN(使能)
      changeTmp1 = 1;
      uc_mem_write(MTK, 0x81060000, &changeTmp1, 4);
    }
  }
  // 跟踪外设寄存器读取（用于发现轮询的寄存器）
  if (data == 0 && address >= 0x81000000 && address < 0x82000000) {
    static u32 seen_addrs[256];
    static int seen_count = 0;
    bool found = false;
    for (int i = 0; i < seen_count; i++) {
      if (seen_addrs[i] == (u32)address) {
        found = true;
        break;
      }
    }
    if (!found && seen_count < 256) {
      seen_addrs[seen_count++] = (u32)address;
      u32 rval = 0;
      uc_mem_read(MTK, address, &rval, 4);
      printf("[POLL-RD] %x = %x\n", (u32)address, rval);
    }
  }
  // 诊断：记录所有 LCD 控制器寄存器写入（0x90000000~0x90000200）
  // 用于理解固件如何配置图层地址/帧传输，定位白屏根因
  if (data == 1 && address >= 0x90000000 && address < 0x90000200) {
    static u32 lcd_seen[128];
    static int lcd_seen_count = 0;
    bool found = false;
    for (int i = 0; i < lcd_seen_count; i++) {
      if (lcd_seen[i] == (u32)address) {
        found = true;
        break;
      }
    }
    uc_reg_read(MTK, UC_ARM_REG_PC, &changeTmp1);
    if (!found && lcd_seen_count < 128) {
      lcd_seen[lcd_seen_count++] = (u32)address;
      printf("[LCD-WR-NEW] %x = %x size=%d pc=%x\n", (u32)address, (u32)value,
             size, changeTmp1);
    }
  }
  // 合并图像时，层数越小越底层，层数越大越顶层
  switch (address) {
  case SIM1_CARD_TYPE_REG:
    changeTmp1 = 0x20;
    uc_mem_write(MTK, (u32)address, &changeTmp1, 1);
    printf("read sim1_card_type(%x)\n", lastAddress);
    break;
  case SIM2_CARD_TYPE_REG:
    // sim_MT6302_cardTypeAL=0x100(传统卡)
    // sim_MT6302_cardTypeIR=0x80(红外卡)
    changeTmp1 = 0x20;
    uc_mem_write(MTK, (u32)address, &changeTmp1, 1);
    printf("read sim2_card_type(%x)\n", lastAddress);
    break;
  case SIM1_TIDE:
    if (data == 1)
      SIM_TIDE_HANDLE(&vm_sim1_dev, 0, value);
    break;
  case SIM2_TIDE:
    if (data == 1)
      SIM_TIDE_HANDLE(&vm_sim2_dev, 1, value);
    break;
  case SIM1_IRQ_ENABLE:
    if (data == 1)
      SIM_IRQ_HANDLE(&vm_sim1_dev, 0, value);
    break;
  case SIM2_IRQ_ENABLE:
    if (data == 1)
      SIM_IRQ_HANDLE(&vm_sim2_dev, 1, value);
    break;
  case SIM1_BASE:
    if (data == 1)
      SIM_BASE_HANDLE(&vm_sim1_dev, 0, value);
    break;
  case SIM2_BASE:
    if (data == 1)
      SIM_BASE_HANDLE(&vm_sim2_dev, 1, value);
    break;
  case SIM1_DATA:
    SIM_DATA_HANDLE(&vm_sim1_dev, 0, data, value);
    break;
  case SIM2_DATA:
    SIM_DATA_HANDLE(&vm_sim2_dev, 1, data, value);
    break;
  case 0x82050000: // 写1变0
    changeTmp = 0;
    uc_mem_write(MTK, (u32)address, &changeTmp, 4);
    break;
  case 0xa0000000:
    // 0x8094064 0x809404a过sub_8094040(L1层的)
    changeTmp = 0x5555;
    uc_mem_write(MTK, (u32)address, &changeTmp, 4);
    break;
  case 0xA10003F6:
    changeTmp = 0x8888;
    uc_mem_write(MTK, (u32)address, &changeTmp, 4);
    break;
  /*
// 解决间隔短抛出的assert错误的两个关键变量L1_init有初始化
case 0xF01DC4FC:
  if (data == 1)
  {
      // todo
  }
  break;*/
  case 0x9000000c: // LCD Interface Frame Transfer Register
    // 诊断：记录所有对该寄存器的写入（值/大小/PC），理解帧传输触发条件
    {
      static int __ft_log_count = 0;
      if (__ft_log_count < 40) {
        __ft_log_count++;
        uc_reg_read(MTK, UC_ARM_REG_PC, &changeTmp1);
        printf("[FT-WR] val=%x size=%d pc=%x\n", (u32)value, size, changeTmp1);
      }
    }
    if (value == 0 && data == 1) {
      // 需要更新显示：递增帧序号通知渲染线程
      __atomic_add_fetch(&lcdUpdateSeq, 1, __ATOMIC_SEQ_CST);
      static int __emu_addr_logged = 0;
      if (!__emu_addr_logged) {
        __emu_addr_logged = 1;
        printf("[LCD-ADDR] emu thread: &lcdUpdateSeq=%p val=%u\n",
               (void *)&lcdUpdateSeq,
               __atomic_load_n(&lcdUpdateSeq, __ATOMIC_SEQ_CST));
      }
    }
    break;
  case 0x9000014c: // Layer 3 Address
    if (data == 1) {
      LCD_Layer_Address[3] = value;
      uc_reg_read(MTK, UC_ARM_REG_PC, &changeTmp1);
      printf("[LCD] layer3 addr=%x size=%d pc=%x\n", (u32)value, size,
             changeTmp1);
    }
    break;
  case 0x9000011c: // Layer 2 Address
    if (data == 1) {
      LCD_Layer_Address[2] = value;
      uc_reg_read(MTK, UC_ARM_REG_PC, &changeTmp1);
      printf("[LCD] layer2 addr=%x size=%d pc=%x\n", (u32)value, size,
             changeTmp1);
    }
    break;
  case 0x900000ec: // Layer 1 Address
    if (data == 1) {
      LCD_Layer_Address[1] = value;
      uc_reg_read(MTK, UC_ARM_REG_PC, &changeTmp1);
      printf("[LCD] layer1 addr=%x size=%d pc=%x\n", (u32)value, size,
             changeTmp1);
    }
    break;
  case 0x900000bc: // Layer 0 Address
    if (data == 1) {
      LCD_Layer_Address[0] = value;
      uc_reg_read(MTK, UC_ARM_REG_PC, &changeTmp1);
      printf("[LCD] layer0 addr=%x size=%d pc=%x\n", (u32)value, size,
             changeTmp1);
    }
    break;
  case DMA_MSDC_CONTROL_REG:
    if (data == 1) {
      vm_dma_msdc_config.control = value;
      vm_dma_msdc_config.chanel = (value >> 20) & 0b11111;
      vm_dma_msdc_config.direction = (value >> 18) & 1;
      vm_dma_msdc_config.align = value & 0b11;
      vm_dma_msdc_config.transfer_end_interrupt_enable = (value >> 15) & 1;
    }
    break;
  case DMA_SIM1_CONTROL_REG:
    if (data == 1) {
      vm_dma_sim1_config.control = value;
      vm_dma_sim1_config.chanel = (value >> 20) & 0b11111;
      vm_dma_sim1_config.direction = (value >> 18) & 1;
      vm_dma_sim1_config.align = value & 0b11;
      vm_dma_sim1_config.transfer_end_interrupt_enable = (value >> 15) & 1;
    }
    break;
  case DMA_SIM2_CONTROL_REG:
    if (data == 1) {
      vm_dma_sim2_config.control = value;
      vm_dma_sim2_config.chanel = (value >> 20) & 0b11111;
      vm_dma_sim2_config.direction = (value >> 18) & 1;
      vm_dma_sim2_config.align = value & 0b11;
      vm_dma_sim2_config.transfer_end_interrupt_enable = (value >> 15) & 1;
    }
    break;
  case DMA_MSDC_DATA_ADDR_REG:
    if (data == 1)
      vm_dma_msdc_config.data_addr = value;
    break;
  case DMA_SIM1_DATA_ADDR_REG:
    if (data == 1)
      vm_dma_sim1_config.data_addr = value;
    break;
  case DMA_SIM2_DATA_ADDR_REG:
    if (data == 1)
      vm_dma_sim2_config.data_addr = value;
    break;

  case DMA_MSDC_TRANSFER_COUNT_REG:
    if (data == 1) {
      if (vm_dma_msdc_config.align == DMA_DATA_BYTE_ALIGN_FOUR)
        value *= 4;
      if (vm_dma_msdc_config.align == DMA_DATA_BYTE_ALIGN_TWO)
        value *= 2;
      vm_dma_msdc_config.transfer_count = value;
    }
    break;
  case DMA_SIM1_TRANSFER_COUNT_REG:
    if (data == 1) {
      if (vm_dma_sim1_config.align == DMA_DATA_BYTE_ALIGN_FOUR)
        value *= 4;
      if (vm_dma_sim1_config.align == DMA_DATA_BYTE_ALIGN_TWO)
        value *= 2;
      vm_dma_sim1_config.transfer_count = value;
    }
    break;
  case DMA_SIM2_TRANSFER_COUNT_REG:
    if (data == 1) {
      if (vm_dma_sim2_config.align == DMA_DATA_BYTE_ALIGN_FOUR)
        value *= 4;
      if (vm_dma_sim2_config.align == DMA_DATA_BYTE_ALIGN_TWO)
        value *= 2;
      vm_dma_sim2_config.transfer_count = value;
    }
    break;
  case DMA_MSDC_START_REG:
    // 写入0x8000表示DMA开始运行
    if (data == 1) {
      if (value == 0x8000) {
        if (vm_dma_msdc_config.chanel == MSDC) {
          vm_dma_msdc_config.config_finish = 1;
        } else {
          printf("unhandle msdc dma chanel[%x]\n", vm_dma_msdc_config.chanel);
        }
      }
    }
    break;
  case DMA_SIM1_START_REG:
    // 写入0x8000表示DMA开始运行
    if (data == 1) {
      if (value == 0x8000) {
        if (vm_dma_sim1_config.chanel == 0) {
          vm_dma_sim1_config.config_finish = 1;
          printf("SIM卡1的DMA开启(%d)\n", irq_nested_count);
        } else {
          printf("unhandle sim1 dma chanel[%x]\n", vm_dma_sim1_config.chanel);
        }
      }
    }
    break;
  case DMA_SIM2_START_REG:
    // 写入0x8000表示DMA开始运行
    if (data == 1) {
      if (value == 0x8000) {
        if (vm_dma_sim2_config.chanel == 0x13) {
          printf("SIM卡2的DMA开启\n");
          vm_dma_sim2_config.config_finish = 1;
        } else {
          printf("unhandle sim2 dma chanel[%x]\n", vm_dma_sim2_config.chanel);
        }
      }
    }
    break;
  case 0x810C0090: // 读寄存器，返回0x10过sub_8122d8c的while
  {
    if (data == 0) {
      changeTmp = 0x10;
      uc_mem_write(MTK, (u32)address, &changeTmp, 4);
    }
    break;
  }
  case SD_CMD_STAT_REG: // 读取SD 命令状态寄存器
  {
    changeTmp = 1;
    uc_mem_write(MTK, (u32)address, &changeTmp,
                 4); // 写1表示命令回复成功 2超时 4crc校验错误
    break;
  }
  case SD_DATA_RESP_REG0: { // SD 命令响应数据寄存器
                            // r0,r1,r2,r3每个寄存器占用4字节
    switch (MSDC_CMD_CACHE) {
    case SDC_CMD_CMD0: // 进入SPI模式
      // printf("SD卡 进入SPI模式(%x)\n", SEND_SDDATA_CACHE);
      break;
    case SDC_CMD_CMD1:
      break;
    case SDC_CMD_CMD2: // 用于请求 SD 卡返回 CID (Card Identification
                       // Number)数据(128位响应)
      // printf("SD卡 获取CID寄存器(%x)\n", SEND_SDDATA_CACHE);
      changeTmp1 = 0xF016C1C4;
      uc_mem_write(MTK, SD_DATA_RESP_REG0, &changeTmp1, 4);
      break;
    case SDC_CMD_CMD7: // 用于选择或取消选择一张 SD 卡
      // printf("取消或选择SD卡(%x)\n", SEND_SDDATA_CACHE);
      break;
    case SDC_CMD_CMD8: // 询问SD卡的版本号和电压范围
      changeTmp1 = 0x1aa;
      uc_mem_write(MTK, SD_DATA_RESP_REG0, &changeTmp1, 4);
      break;
    case SDC_CMD_CMD9: // 获取SD卡的CSD寄存器（Card-Specific Data
                       // Register）(128位响应)
      // printf("SD卡 获取CSD寄存器(%x)\n", SEND_SDDATA_CACHE);
      //  changeTmp1 = 0x400E0032;//原始数据
      changeTmp1 = 0x0000e004; // int*转换到char*
      uc_mem_write(MTK, SD_DATA_RESP_REG0, &changeTmp1, 4);
      break;
    case SDC_CMD_CMD55: // 用于通知SD卡，下一个命令将是应用命令（ACMD）
      // printf("SD卡ACMD模式开启(%x)\n", SEND_SDDATA_CACHE);
      changeTmp1 = 0x20;
      uc_mem_write(MTK, SD_DATA_RESP_REG0, &changeTmp1, 4);
      break;
    case SDC_CMD_CMD41_SD: // 初始化SD命令
      // printf("初始化SD卡\n");
      //  bit 31 = 1：卡已经准备好，可以进行后续操作。
      //  bit 30 = 0：该卡为标准容量卡 SDSC，不是 SDHC/SDXC 高容量卡。
      //  bit 23-15 = 0xFF：卡支持的电压范围是 2.7V到3.6V。
      changeTmp1 = 0x80FF8000; // 普通容量SD卡
      uc_mem_write(MTK, SD_DATA_RESP_REG0, &changeTmp1, 4);
      break;
    case SDC_CMD_CMD3_SD: // SEND_RELATIVE_ADDR (RCA)在 SD
                          // 卡的初始化过程中为卡分配一个相对地址
      // printf("SD卡 分配相对地址(%x)\n", SEND_SDDATA_CACHE);
      changeTmp1 = 0x3001;
      uc_mem_write(MTK, SD_DATA_RESP_REG0, &changeTmp1, 4);
      break;
    case SDC_CMD_CMD12: // 结束连续多数据块传输
      // printf("结束SD卡连续读\n");
      break;
    case SDC_CMD_CMD13: // 查询 SD 卡的状态，并返回卡的当前状态信息
      // printf("SD卡 查询SD卡状态(%x)\n", SEND_SDDATA_CACHE);
      // 0x100 = R1_READY_FOR_DATA_8
      changeTmp1 = 0x100;
      uc_mem_write(MTK, SD_DATA_RESP_REG0, &changeTmp1, 4);
      break;
    case SDC_CMD_CMD16: // 该命令用于设置数据块的长度
      // printf("SD卡 设置SD数据块长度(%x)\n", SEND_SDDATA_CACHE);
      // DMA_Transfer_Bytes_Count = SEND_SDDATA_CACHE;
      break;
    case SDC_CMD_CMD18: // 读取多个数据块
    case SDC_CMD_CMD17: // 读取单个数据块
      if (vm_dma_msdc_config.config_finish == 1) {
        dataCachePtr =
            readSDFile(MSDC_DATA_ADDR, vm_dma_msdc_config.transfer_count);
        if (dataCachePtr != NULL) {
          uc_mem_write(MTK, vm_dma_msdc_config.data_addr, dataCachePtr,
                       vm_dma_msdc_config.transfer_count);
          free(dataCachePtr);
        }
        // msdc dma传输完成
        vm_dma_msdc_config.config_finish = 0;
        changeTmp = 0x8000;
        uc_mem_write(MTK, SDC_DATSTA_REG, &changeTmp, 4);
        if (vm_dma_msdc_config.transfer_end_interrupt_enable == 1) {
          vm_dma_msdc_config.transfer_end_interrupt_enable = 0;
          StartCallback(0x816D9F0 + 1, 0);
        }
      }
      //  printf("调用地址(%x)\n", lastAddress);
      break;
    case SDC_CMD_CMD25: // 写多个数据块
    case SDC_CMD_CMD24: // 写单个数据块
      if (vm_dma_msdc_config.config_finish == 1) {
        vm_dma_msdc_config.config_finish = 0;
        uc_mem_read(MTK, vm_dma_msdc_config.data_addr,
                    vm_dma_msdc_config.cacheBuffer,
                    vm_dma_msdc_config.transfer_count);
        writeSDFile(vm_dma_msdc_config.cacheBuffer, MSDC_DATA_ADDR,
                    vm_dma_msdc_config.transfer_count);
        changeTmp = 0x8000;
        uc_mem_write(MTK, SDC_DATSTA_REG, &changeTmp, 4);
        if (vm_dma_msdc_config.transfer_end_interrupt_enable == 1) {
          vm_dma_msdc_config.transfer_end_interrupt_enable = 0;
          StartCallback(0x816D9F0 + 1, 0);
        }
      }
      break;
    case SDC_CMD_ACMD42: // 卡检测信号通常用于检测 SD 卡是否插入或取出
      // printf("SD卡 检查是否插入或取出(%x)\n", SEND_SDDATA_CACHE);
      break;
    case SDC_CMD_ACMD51: // 请求 SD 卡返回其 SCR (SD Card Configuration
                         // Register)寄存器
      // printf("SD卡 读取SCR寄存器(%x)\n", SEND_SDCMD_CACHE);
      break;
    default:
      // printf("未处理SD_DATA_RESP_REG_0(%x,CMD:%x)", SEND_SDDATA_CACHE,
      // SEND_SDCMD_CACHE); printf("(%x)\n", lastAddress);
      break;
    }
    break;
  }
  case SD_DATA_RESP_REG1: {
    switch (MSDC_CMD_CACHE) {
    case SDC_CMD_CMD2: // 返回CID寄存器
      changeTmp1 = 0x77;
      uc_mem_write(MTK, SD_DATA_RESP_REG1, &changeTmp1, 4);
      break;
    case SDC_CMD_CMD9: // 返回CSD寄存器
      // changeTmp1 = 0x77590000;
      changeTmp1 = 0x000ff577; // int*转换到char*
      uc_mem_write(MTK, SD_DATA_RESP_REG1, &changeTmp1, 4);
      break;
    default:
      // printf("未处理SD_DATA_RESP_REG_1(CMD:%x)", SEND_SDCMD_CACHE);
      // printf("(%x)\n", lastAddress);
      break;
    }
    break;
  }
  case SD_DATA_RESP_REG2: {
    switch (MSDC_CMD_CACHE) {
    case SDC_CMD_CMD2: // 返回CID寄存器
      changeTmp1 = 0;
      uc_mem_write(MTK, SD_DATA_RESP_REG2, &changeTmp1, 4);
      break;
    case SDC_CMD_CMD9: // 返回CSD寄存器
      // changeTmp1 = 0x7FF09000;
      changeTmp1 = 0x00090ff7; // int*转换到char*
      uc_mem_write(MTK, SD_DATA_RESP_REG2, &changeTmp1, 4);
      break;
    case SDC_CMD_CMD17: //?
      break;
    default:
      // printf("未处理SD_DATA_RESP_REG_2(CMD:%x)", SEND_SDCMD_CACHE);
      // printf("(%x)\n", lastAddress);
      break;
    }
    break;
  }
  case SD_DATA_RESP_REG3: {

    switch (MSDC_CMD_CACHE) {
    case SDC_CMD_CMD2: // 返回CID寄存器
      changeTmp1 = 0x3;
      uc_mem_write(MTK, SD_DATA_RESP_REG3, &changeTmp1, 4);
      break;
    case SDC_CMD_CMD9: // 返回CSD寄存器
      // changeTmp1 = 0x0A400000;
      changeTmp1 = 0x000004a0; // int*转换到char*
      uc_mem_write(MTK, SD_DATA_RESP_REG3, &changeTmp1, 4);
      break;
    case SDC_CMD_ACMD51: // 读取SCR寄存器
      changeTmp1 = 0;
      uc_mem_write(MTK, SD_DATA_RESP_REG3, &changeTmp1, 4);
      break;
    default:
      // printf("未处理SD_DATA_RESP_REG_3(CMD:%x)", SEND_SDCMD_CACHE);
      //  printf("(%x)\n", lastAddress);
      break;
    }
    break;
  }
  case SD_CMD_RESP_REG0: {
    switch (MSDC_CMD_CACHE) {
    case 0:
      break;
    case SDC_CMD_CMD2: // CID响应
      changeTmp1 = 0xF016C1C4;
      uc_mem_write(MTK, SD_CMD_RESP_REG0, &changeTmp1, 4);
      break;
    case SDC_CMD_CMD7:
      break;
    case SDC_CMD_CMD13: //?
      break;
    case SDC_CMD_CMD16: //?
      break;
    case SDC_CMD_CMD17: //?
      break;
    case SDC_CMD_CMD18: //?
      break;
    case SDC_CMD_CMD24: //?
      break;
    case SDC_CMD_ACMD42:
      break;
    default:
      // printf("未处理SD_DATA_RESP_REG_0(ACMD:%x)", SEND_SDCMD_CACHE);
      //  printf("(%x)\n", lastAddress);
      break;
    }
    break;
  }
  case SD_CMD_RESP_REG1: {
    switch (MSDC_CMD_CACHE) {
    case SDC_CMD_CMD2:
      changeTmp1 = 0x77;
      uc_mem_write(MTK, SD_CMD_RESP_REG1, &changeTmp1, 4);
      break;
    case SDC_CMD_CMD13:
      break;
    case SDC_CMD_CMD16:
      break;
    case SDC_CMD_CMD17:
      break;
    case SDC_CMD_CMD18:
      break;
    case SDC_CMD_CMD55:
      break;
    case SDC_CMD_ACMD51:
      break;
    default:
      changeTmp = 0;
      uc_mem_write(MTK, SD_CMD_RESP_REG1, &changeTmp, 4);
      //  printf("未处理SD_DATA_RESP_REG_1(ACMD:%x)", SEND_SDCMD_CACHE);
      //  printf("(%x)\n", lastAddress);
      break;
    }
    break;
  }
  case SD_CMD_RESP_REG2: {
    switch (MSDC_CMD_CACHE) {
    case 0:
      break;
    case SDC_CMD_CMD2:
      changeTmp1 = 0;
      uc_mem_write(MTK, SD_CMD_RESP_REG2, &changeTmp1, 4);
      break;
    case SDC_CMD_CMD3_SD:
      break;
    case SDC_CMD_CMD7:
      break;
    case SDC_CMD_CMD8:
      break;
    case SDC_CMD_CMD9:
      break;
    case SDC_CMD_CMD12:
      break;
    case SDC_CMD_CMD13: // 查询 SD 卡的状态，并返回卡的当前状态信息
      break;
    case SDC_CMD_CMD17:
      break;
    case SDC_CMD_CMD18:
      break;
    case SDC_CMD_CMD24:
      break;
    case 0x90:
      break;
    case SDC_CMD_CMD55:
      break;
    case SDC_CMD_ACMD51:
      break;
    case 0x40000000:
      break;
    default:
      // printf("未处理SD_DATA_RESP_REG_2(ACMD:%x)", SEND_SDCMD_CACHE);
      //  printf("(%x)\n", lastAddress);
      break;
    }
    break;
  }
  case SD_CMD_RESP_REG3: {
    switch (MSDC_CMD_CACHE) {
    case SDC_CMD_CMD2:
      changeTmp1 = 0x3;
      uc_mem_write(MTK, SD_CMD_RESP_REG3, &changeTmp1, 4);
      break;
    case 0x8b3:
      break;
    default:
      // printf("未处理SD_DATA_RESP_REG_3(ACMD:%x)", SEND_SDCMD_CACHE);
      // printf("(%x)\n", lastAddress);
      break;
    }
    break;
  }

  case SD_ARG_REG: // 读取SD 参数寄存器
  {
    if (data == 1) {
      MSDC_DATA_ADDR = value;
    }
    break;
  }
  case SD_CMD_REG: // SD 命令寄存器
  {
    if (data == 1) {
      // 取0x40000000后16位
      MSDC_CMD_CACHE = value & 0xffff;
    }
    break;
  }
  case 0xF015E327: {
    if (value == 0 && data == 1) {
      show_notification("warning", "sd filesystem mount fail");
    }
    break;
  }
  case IRQ_MASK_SET_L: // 置1表示禁用对应mask位置，表示不进入中断处理函数
  {
    if (data == 1) // 禁止中断
    {
      IRQ_MASK_SET_L_Data &= ~value;
      printf("[MASK] disable %x @%x -> enabled=%x\n", (u32)value, lastAddress,
             IRQ_MASK_SET_L_Data);
    }

    break;
  }
  case IRQ_CLR_MASK_L: // 置1表示可以进入中断处理函数
  {
    if (data == 1) {
      IRQ_MASK_SET_L_Data |= value;
      printf("[MASK] enable %x @%x -> enabled=%x\n", (u32)value, lastAddress,
             IRQ_MASK_SET_L_Data);
    }
    break;
  }

  case RW_SFI_OUTPUT_LEN_REG: // 输出到Flash寄存器的字节数
    if (data == 1) {
      SF_C_Frame.sendDataCount = value;
    }
    break;
  case RW_SFI_INPUT_LEN_REG: // 从Flash寄存器读取的字节数
    if (data == 1) {
      SF_C_Frame.readDataCount = value;
    }
    break;
  case RW_SFI_MAC_CTL: // Flash控制寄存器
  {
    if (data == 1) {
      changeTmp1 = value;
      if ((changeTmp1 & 0xc) == 0xc) {
        if (SF_C_Frame.cmdRev == 0) {
          SF_C_Frame.cmdRev = 1; // 命令接收完成
        }
      }
    } else {
      if (SF_C_Frame.cmdRev == 1) {
        changeTmp1 = SF_C_Frame.cacheData[0];
        SF_C_Frame.cmd = changeTmp1 & 0xff;
        SF_C_Frame.address = (changeTmp1 >> 24) |
                             (((changeTmp1 >> 16) & 0xff) << 8) |
                             (((changeTmp1 >> 8) & 0xff) << 16);
        switch (SF_C_Frame.cmd) {
        case 0x2: // SF_CMD_PAGE_PROG
                  // 计算页地址
                  // changeTmp1 = (SF_C_Frame.address / 256) * 256;
          // 分别是原前8位，中8位，高8位
          // printf("flash addr::%x\n", SF_C_Frame.address);
          // 减去1cmd 3addr 就是实际写入长度，所以是 - 4
          //  地址4字节对齐
          changeTmp = 0x8000000 | SF_C_Frame.address;
          uint64_t start = (uint64_t)(&SF_C_Frame.cacheData);
          SF_C_Frame.sendDataCount -= 4; // 减去4字节(1字节命令和3字节地址)
          uc_mem_write(MTK, changeTmp, (void *)(uintptr_t)(start + 4),
                       SF_C_Frame.sendDataCount);
          break;
        case 0x5: // SF_CMD_READ_SR
          changeTmp = SF_C_Frame.SR_REG[0];
          changeTmp |= (SF_C_Frame.SR_REG[1] << 8);
          changeTmp |= (SF_C_Frame.SR_REG[2] << 16);
          // changeTmp = 0; // 表示不忙
          uc_mem_write(MTK, RW_SFI_GPRAM_DATA_REG, &changeTmp, 4);
          break;
        case 0x1: // SF_CMD_WRITE_SR
          changeTmp = SF_C_Frame.cacheData[0];
          SF_C_Frame.SR_REG[0] = changeTmp & 0xff;
          SF_C_Frame.SR_REG[1] = (changeTmp >> 8) & 0xff;
          SF_C_Frame.SR_REG[2] = (changeTmp >> 16) & 0xff;
          break;
        case 0x6:  // SF_CMD_WREN
        case 0xb9: // SF_CMD_ENTER_DPD
        case 0xaf: // SF_CMD_READ_ID_QPI
        case 0x38: // SF_CMD_SST_QPIEN
          break;
        case 0x9f: // SF_CMD_READ_ID 读取三字节Flash ID信息
          changeTmp = 1;
          uc_mem_write(MTK, RW_SFI_GPRAM_DATA_REG, &changeTmp, 4);
          changeTmp = 2;
          uc_mem_write(MTK, RW_SFI_GPRAM_DATA_REG + 4, &changeTmp, 4);
          changeTmp = 3;
          uc_mem_write(MTK, RW_SFI_GPRAM_DATA_REG + 8, &changeTmp, 4);
          break;
        case 0xc0: // SF_CMD_SST_SET_BURST_LENGTH
          break;
        default:
          // printf("unhandle flash cmd[%x]\n", SF_C_Frame.cmd);
          break;
        }
        SF_C_Frame.cmdRev = 0;
        SF_C_Frame.cmd = 0;
        changeTmp = 2;
        uc_mem_write(MTK, RW_SFI_MAC_CTL, &changeTmp, 4);
      }
    }
    break;
  }

  default:
    // 修复：原条件 address <= (RW_SFI_GPRAM_DATA_REG + 256) 用 <= 允许索引 64
    // 越界。改用 < 配合数组实际大小，并加索引边界检查。
    if (address >= RW_SFI_GPRAM_DATA_REG &&
        address < (RW_SFI_GPRAM_DATA_REG + sizeof(SF_C_Frame.cacheData))) {
      if (data == 1) {
        u32 off = address - RW_SFI_GPRAM_DATA_REG;
        off /= 4;
        if (off < (sizeof(SF_C_Frame.cacheData) / sizeof(u32))) {
          SF_C_Frame.cacheData[off] = value;
        }
      }
    }
    /*
    // 声音相关寄存器
    if (address >= 0x83000000 && address <= 0x84000000)
    {
        if (data == 1)
        {
            printf("[Sound]%x", address);
            printf(" %x\n", value);
        }
    }*/
    /*
    if (data == 2)
    {
        sprintf(globalSprintfBuff, "address (%x) is unmapping", address);
        plat_confirm("memory read error", globalSprintfBuff);
    }
    else if (data == 3)
    {
        sprintf(globalSprintfBuff, "address(%x) is unmapping", address);
        plat_confirm("memory write error", globalSprintfBuff);
    }
    else if (data == 4)
    {
        sprintf(globalSprintfBuff, "address (%x),code is %d", address, data);
        plat_confirm("error memory operation", globalSprintfBuff);
    }*/
    break;
  }
  /*
      if (address == 0x4b000 && data == 1)
      {
          printf("la======%x====", lastAddress);
          address=0;
      }*/
}

// 是否禁用IRQ中断
bool isIRQ_Disable(u32 cpsr) { return (cpsr & (1 << 7)); }
// 校验CPSR模式位是否合法（unicorn 2.1.x 在 bank_number() 中对非法模式会
// 触发 g_assert_not_reached 直接 abort，跨平台下需要主动防御）
bool isValidArmMode(u32 cpsr) {
  switch (cpsr & 0x1f) {
  case 0x10: // USR
  case 0x1f: // SYS
  case 0x13: // SVC
  case 0x17: // ABT
  case 0x1b: // UND
  case 0x11: // IRQ
  case 0x1a: // FIQ
  case 0x16: // MON
    return true;
  default:
    return false;
  }
}
// 获取真机内存地址
char *getRealMemPtr(u32 ptr) {
  if (ptr > 0xf0000000) {
    return ptr - 0xf0000000 + RAMF0_POOL;
  } else if (ptr > 0x40000000) {
    return ptr - 0x40000000 + RAM40_POOL;
  } else
    return RAM_MEMPOOL + ptr;
}

void SimulatePressKey(u8 key, u8 is_press) {
  u8 kv;
  bool found = false;
  for (u8 i = 0; i < 72; i++) {
    if (keypaddef[i] == key) {
      found = true;
      kv = i;
      break;
    }
  }
  if (found) {
    // kv是对应的寄存器第几位
    changeTmp = 1;                                // 状态改变
    uc_mem_write(MTK, 0x81070000, &changeTmp, 4); // 有按键按下
    changeTmp = (kv >= 0 && kv < 16) ? (is_press << kv) : 0;
    changeTmp = 0xffff & (~changeTmp);
    uc_mem_write(MTK, 0x81070004, &changeTmp, 2);
    changeTmp = (kv >= 16 && kv < 32) ? (is_press << (kv - 16)) : 0;
    changeTmp = 0xffff & (~changeTmp);
    uc_mem_write(MTK, 0x81070008, &changeTmp, 2);
    changeTmp = (kv >= 32 && kv < 48) ? (is_press << (kv - 32)) : 0;
    changeTmp = 0xffff & (~changeTmp);
    uc_mem_write(MTK, 0x8107000C, &changeTmp, 2);
    changeTmp = (kv >= 48 && kv < 64) ? (is_press << (kv - 48)) : 0;
    changeTmp = 0xffff & (~changeTmp);
    uc_mem_write(MTK, 0x81070010, &changeTmp, 2);
    // 连续按下间隔 t = v / 32ms
    changeTmp = 32;
    uc_mem_write(MTK, 0x81070018, &changeTmp, 2);
  }
}

/**
 * pc指针指向此地址时执行(未执行此地址的指令)
 */

void hookCodeCallBack(uc_engine *uc, uint64_t address, uint32_t size,
                      void *user_data) {
  switch (address) {
  case 0x8370220: // 直接返回开机流程任务全部完成
    changeTmp1 = 1;
    uc_reg_write(MTK, UC_ARM_REG_R0, &changeTmp1);
    break;
  case 0x81b38d0:
    uc_reg_read(MTK, UC_ARM_REG_R1, &changeTmp1);
    printf("l1audio_sethandler(%x)\n", changeTmp1);
    break;
  case 0x8087256:
    uc_reg_read(MTK, UC_ARM_REG_R0, &changeTmp1);
    // changeTmp1 = 0x20;
    // uc_reg_write(MTK, UC_ARM_REG_R0, &changeTmp1);
    printf("sim_check_status v26(%x)\n", changeTmp1);
    break;
  case 0x80D2EE0:
    uc_reg_read(MTK, UC_ARM_REG_R2, &changeTmp1);
    lastSIM_DMA_ADDR = changeTmp1;
    printf("SIM_CMD(r0,r1,rx_result:%x)\n", changeTmp1);
    break;
  case 0x819f5b4:
    uc_reg_read(MTK, UC_ARM_REG_R0, &changeTmp1);
    uc_mem_read(MTK, changeTmp1, &globalSprintfBuff, 128);
    printf("kal_debug_print(%s)(%x)\n", globalSprintfBuff, lastAddress);
    break;
  case 0x82D2A22: // mr_sprintf
    uc_mem_read(MTK, 0xF028EDC4, &globalSprintfBuff, 128);
    printf("mr_sprintf(%s)\n", globalSprintfBuff);
    break;
    /*
case 0x823dbe0:
    uc_reg_read(MTK, UC_ARM_REG_R1, &changeTmp1);
    uc_mem_read(MTK, changeTmp1, &globalSprintfBuff, 128);
    printf("kal_trace_mr(%s)\n", globalSprintfBuff);
    break;*/
  case 0x81a4d54:
    uc_reg_read(MTK, UC_ARM_REG_R0, &changeTmp1);
    uc_mem_read(MTK, changeTmp1, &globalSprintfBuff, 128);
    printf("dbg_print(%s)[%x]\n", globalSprintfBuff, lastAddress);
    break;

    /*
case 0x8240088:
    uc_reg_read(MTK, UC_ARM_REG_R1, &changeTmp1);
    uc_mem_read(MTK, changeTmp1, &globalSprintfBuff, 128);
    printf("kal_sprintf(%s)\n", globalSprintfBuff);
    break;

case 0x819f5b4:
    uc_reg_read(MTK, UC_ARM_REG_R0, &changeTmp1);
    uc_mem_read(MTK, changeTmp1, &globalSprintfBuff, 128);
    printf("kal_debug_print(%s)\n", globalSprintfBuff);
    break;*/
  case 0x83D1C28: // mr_mem_get()
    changeTmp1 = 0;
    uc_mem_write(MTK, 0xF0166068, &changeTmp1,
                 4); // 为什么在初始化的时候这里设置为1，原本应该为0
    break;
  case 0x83890C8:
    // srv_charbat_get_charger_status默认返回1，是充电状态
    changeTmp1 = 1;
    uc_reg_write(MTK, UC_ARM_REG_R0, &changeTmp1);
    break;
  case 0x80E7482:
    // todo 强制过 nvram_util_caculate_checksum检测，原因后面再看
    uc_reg_read(MTK, UC_ARM_REG_R0, &changeTmp);
    uc_reg_read(MTK, UC_ARM_REG_R2, &changeTmp1);
    // printf("nvram_checksum_compare(%x,%x)\n", changeTmp, changeTmp1);
    uc_reg_write(MTK, UC_ARM_REG_R2, &changeTmp);
    break;
  case 0x8093FB2: // 强制过8093ffa方法
    changeTmp = 1;
    uc_reg_write(MTK, UC_ARM_REG_R0, &changeTmp);
    break;
  case 0x80D2CA4:
    // 过sub_80D2CA4，不知道在做什么
    uc_reg_read(MTK, UC_ARM_REG_R5, &changeTmp);
    changeTmp2 = 0xff;
    uc_mem_write(MTK, changeTmp + 3, &changeTmp2, 1);
    break;
  case 0x80601ec:
  case 0x80601ac: // 过sub_8060194的while(L1D_WIN_Init_SetCommonEvent)
                  // 暂时去不掉
    uc_reg_read(MTK, UC_ARM_REG_R0, &changeTmp);
    uc_mem_write(MTK, TMDA_BASE, &changeTmp, 4);
    break;
  case 0x8223F66: // 过sub_8223f5c(L1层的) 暂时去不掉
    changeTmp = 0;
    uc_reg_write(MTK, UC_ARM_REG_R0, &changeTmp);
    break;
  case 0x800DA28: // 暂时去不掉
    changeTmp = 0;
    uc_reg_write(MTK, UC_ARM_REG_R0, &changeTmp);
    break;
  default:
    break;
  }
  lastAddress = address;
}
// 通过中断进行回调
bool StartInterrupt(u32 irq_line, u32 lastAddr) {
  if (IRQ_MASK_SET_L_Data & (1 << irq_line)) {
    uc_reg_read(MTK, UC_ARM_REG_CPSR, &changeTmp);
    if (!isIRQ_Disable(changeTmp)) {
      changeTmp1 = CPU_ISR_CB_ADDRESS + 4;
      SaveCpuContext(isrStackList[irq_nested_count++], lastAddr);

      uc_reg_write(MTK, UC_ARM_REG_LR, &changeTmp1); // LR更新为特殊寄存器

      changeTmp1 = irq_line;
      uc_mem_write(MTK, IRQ_Status, &changeTmp1, 4);

      changeTmp1 = IRQ_HANDLER;
      // 跳转到中断入口
      uc_reg_write(MTK, UC_ARM_REG_PC, &changeTmp1);
      return true;
    }
  }
  return false;
}
/**
 * 执行函数回调
 */
void StartCallback(u32 callbackFuncAddr, u32 r0) {
  u32 backAddr;
  u32 lr = CPU_ISR_CB_ADDRESS + 8;
  uc_reg_read(MTK, UC_ARM_REG_PC, &backAddr);

  SaveCpuContext(stackCallback, backAddr);
  stackCallbackValid = true;
  // 开始回调
  uc_reg_write(MTK, UC_ARM_REG_R0, &r0);
  uc_reg_write(MTK, UC_ARM_REG_PC, &callbackFuncAddr);
  uc_reg_write(MTK, UC_ARM_REG_LR, &lr);
}

void SaveCpuContext(u32 *stackCallbackPtr, u32 backAddr) {
  uc_reg_read(MTK, UC_ARM_REG_CPSR, stackCallbackPtr);
  if (*stackCallbackPtr & 0x20)
    backAddr += 1;
  // 逐个读取寄存器（避免 uc_reg_read_batch 在 unicorn 2.1.x 中的潜在问题）
  u32 *p = stackCallbackPtr + 1;
  uc_reg_read(MTK, UC_ARM_REG_R0, p);
  uc_reg_read(MTK, UC_ARM_REG_R1, p + 1);
  uc_reg_read(MTK, UC_ARM_REG_R2, p + 2);
  uc_reg_read(MTK, UC_ARM_REG_R3, p + 3);
  uc_reg_read(MTK, UC_ARM_REG_R4, p + 4);
  uc_reg_read(MTK, UC_ARM_REG_R5, p + 5);
  uc_reg_read(MTK, UC_ARM_REG_R6, p + 6);
  uc_reg_read(MTK, UC_ARM_REG_R7, p + 7);
  uc_reg_read(MTK, UC_ARM_REG_R8, p + 8);
  uc_reg_read(MTK, UC_ARM_REG_R9, p + 9);
  uc_reg_read(MTK, UC_ARM_REG_R10, p + 10);
  uc_reg_read(MTK, UC_ARM_REG_R11, p + 11);
  uc_reg_read(MTK, UC_ARM_REG_R12, p + 12);
  uc_reg_read(MTK, UC_ARM_REG_SP, p + 13);
  uc_reg_read(MTK, UC_ARM_REG_LR, p + 14);
  p[15] = backAddr;
}

void RestoreCpuContext(u32 *stackCallbackPtr) {
  // 先单独写CPSR，确保模式切换在分组寄存器(R13/R14)写入之前完成。
  // unicorn 2.1.x 的 uc_reg_write_batch 一次性写CPSR+R13时，若模式位非法或
  // 模式切换未生效就访问 banked 寄存器，会在 bank_number() 中 g_assert 直接
  // abort。分离写入可规避该问题。
  u32 cpsr = stackCallbackPtr[0];
  if (!isValidArmMode(cpsr)) {
    // 保存的上下文非法（未初始化或栈下溢），回退到SVC模式避免崩溃
    cpsr = (cpsr & ~0x1f) | 0x13;
  }
  uc_reg_write(MTK, UC_ARM_REG_CPSR, &cpsr);
  // 逐个写其余寄存器（避免 uc_reg_write_batch 在 unicorn 2.1.x 中的潜在问题）
  u32 *p = stackCallbackPtr + 1;
  uc_reg_write(MTK, UC_ARM_REG_R0, p);
  uc_reg_write(MTK, UC_ARM_REG_R1, p + 1);
  uc_reg_write(MTK, UC_ARM_REG_R2, p + 2);
  uc_reg_write(MTK, UC_ARM_REG_R3, p + 3);
  uc_reg_write(MTK, UC_ARM_REG_R4, p + 4);
  uc_reg_write(MTK, UC_ARM_REG_R5, p + 5);
  uc_reg_write(MTK, UC_ARM_REG_R6, p + 6);
  uc_reg_write(MTK, UC_ARM_REG_R7, p + 7);
  uc_reg_write(MTK, UC_ARM_REG_R8, p + 8);
  uc_reg_write(MTK, UC_ARM_REG_R9, p + 9);
  uc_reg_write(MTK, UC_ARM_REG_R10, p + 10);
  uc_reg_write(MTK, UC_ARM_REG_R11, p + 11);
  uc_reg_write(MTK, UC_ARM_REG_R12, p + 12);
  uc_reg_write(MTK, UC_ARM_REG_SP, p + 13);
  uc_reg_write(MTK, UC_ARM_REG_LR, p + 14);
  uc_reg_write(MTK, UC_ARM_REG_PC, p + 15);
}