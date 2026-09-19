// 跨平台网络实现：使用 SDL_net（SDL 官方跨平台网络库）
// SDL_net 内部已处理好各平台差异（含 Windows 的 WSAStartup），无需任何 #ifdef _WIN32 / winsock 代码。
#include <SDL2/SDL_net.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>

#define BUFFER_SIZE 8192
char buffer[BUFFER_SIZE];
char request[BUFFER_SIZE];

typedef struct socket_handle {
  char ip[1024];
  char sendBuff[4096];
  char revBuff[4096];
  char port[5];
  char state;
  struct socket_handle *next;
  struct socket_handle *prev;
  char handle;
  TCPsocket sock; // SDL_net 的 TCP 套接字，替代裸 socket_t
  uint32_t r;
} socketHandle;

socketHandle *socketHandleHead;

// 懒初始化 SDL_net（必须在 SDL_Init 之后调用，网络功能首次使用时触发即可）
static int net_inited = 0;
static int ensure_net(void) {
  if (!net_inited) {
    if (SDLNet_Init() < 0) {
      printf("SDLNet_Init failed: %s\n", SDLNet_GetError());
      return 0;
    }
    net_inited = 1;
  }
  return 1;
}

uint32_t get_host_ip_inner(char *host) {
  IPaddress ipaddr;

  // 替换 host（联机功能固定走指定服务器）
  if (!strcmp(host, "spd.skymobiapp.com") ||
      !strcmp(host, "applist2.sky-mobi.net")) {
    host = "43.136.107.137";
  }

  if (!ensure_net())
    return 0;

  if (SDLNet_ResolveHost(&ipaddr, host, 80) != 0) {
    printf("getHost(%s)Failed: %s\n", host, SDLNet_GetError());
    return 0;
  }

  printf("getHost(%s)(%s)\n", host, SDLNet_ResolveIP(&ipaddr));
  // ipaddr.host 为网络字节序，与 in_addr.s_addr 同布局，沿用原字节序换算
  uint32_t ip = ipaddr.host;
  return (ip << 24) | (((ip >> 8) & 0xff) << 16) | (((ip >> 16) & 0xff) << 8) |
         (ip >> 24);
}

// 连接到 socket（客户端模式：IPaddress.port != 0 即触发 connect）
int connect_socket_inner(socketHandle *handle) {
  IPaddress ipaddr;

  if (!ensure_net())
    return 0;

  if (SDLNet_ResolveHost(&ipaddr, handle->ip, (Uint16)atoi(handle->port)) != 0) {
    printf("getaddrinfo failed: %s\n", SDLNet_GetError());
    return 0;
  }

  handle->sock = SDLNet_TCP_Open(&ipaddr);
  if (handle->sock == NULL) {
    printf("Connection failed: %s\n", SDLNet_GetError());
    return 0;
  }
  return 1; // 连接成功
}

// 重定向 ip 与 port（关闭旧连接，按新地址重建）
int redirect_socket_inner(socketHandle *handle) {
  if (handle->sock != NULL) {
    SDLNet_TCP_Close(handle->sock);
    handle->sock = NULL;
  }

  IPaddress ipaddr;

  if (!ensure_net())
    return 0;

  if (SDLNet_ResolveHost(&ipaddr, handle->ip, (Uint16)atoi(handle->port)) != 0) {
    printf("getaddrinfo failed: %s\n", SDLNet_GetError());
    return 0;
  }

  handle->sock = SDLNet_TCP_Open(&ipaddr);
  if (handle->sock == NULL) {
    printf("Connection failed: %s\n", SDLNet_GetError());
    return 0;
  }
  return 1;
}

// 返回已发送的字节数，-1 表示失败
int send_socket_inner(socketHandle *handle, int len) {
  int r = SDLNet_TCP_Send(handle->sock, handle->sendBuff, len);
  if (r < len) {
    printf("send failed: %s\n", SDLNet_GetError());
    return -1;
  }
  return r;
}

int receive_socket_inner(socketHandle *handle, int len) {
  return (int)SDLNet_TCP_Recv(handle->sock, handle->revBuff, len);
}

void close_socket_inner(socketHandle *handle) {
  if (handle->sock != NULL) {
    SDLNet_TCP_Close(handle->sock);
    handle->sock = NULL;
  }
}
