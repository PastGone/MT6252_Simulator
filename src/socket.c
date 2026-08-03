#ifdef _WIN32
#include <winsock2.h>
#include <ws2tcpip.h>
#else
#include <arpa/inet.h>
#include <errno.h>
#include <netdb.h>
#include <netinet/in.h>
#include <stdint.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>
#endif
#include <stdio.h>
#include <stdlib.h>

#define BUFFER_SIZE 8192
char buffer[BUFFER_SIZE];
char request[BUFFER_SIZE];

/* Platform abstraction macros */
#ifdef _WIN32
typedef SOCKET socket_t;
#define INVALID_SOCKET_FD INVALID_SOCKET
#define SOCKET_ERROR_FD SOCKET_ERROR
#define SOCKET_ERRNO WSAGetLastError()
#define CLOSE_SOCKET(s) closesocket(s)
#define GET_IP_ADDR(addr) ((addr)->S_un.S_addr)
#else
typedef int socket_t;
#define INVALID_SOCKET_FD (-1)
#define SOCKET_ERROR_FD (-1)
#define SOCKET_ERRNO errno
#define CLOSE_SOCKET(s) close(s)
#define GET_IP_ADDR(addr) ((addr)->s_addr)
typedef uint32_t UINT32;
#endif

typedef struct socket_handle {
  char ip[1024];
  char sendBuff[4096];
  char revBuff[4096];
  char port[5];
  char state;
  struct socket_handle *next;
  struct socket_handle *prev;
  char handle;
#ifdef _WIN32
  WSADATA wsaData;
#endif
  socket_t sock;
  UINT32 r;
  struct addrinfo hints;
  struct addrinfo *res;

} socketHandle;

socketHandle *socketHandleHead;

UINT32 get_host_ip_inner(char *host) {
  struct addrinfo hints, *res;
  UINT32 r;

  // 替换host
  if (!strcmp(host, "spd.skymobiapp.com") ||
      !strcmp(host, "applist2.sky-mobi.net")) {
    host = "43.136.107.137";
  }
#ifdef _WIN32
  // 初始化 Winsock
  WSADATA wsaData;
  r = WSAStartup(MAKEWORD(2, 2), &wsaData);
  if (r != 0) {
    printf("WSAStartup failed: %d\n", r);
    return 1;
  }
#endif
  // 解析主机名为 IP 地址
  memset(&hints, 0, sizeof(hints));
  hints.ai_family = AF_INET;       // IPv4
  hints.ai_socktype = SOCK_STREAM; // 流套接字
  hints.ai_protocol = IPPROTO_TCP; // TCP 协议

  r = getaddrinfo(host, "80", &hints, &res);
  if (r != 0) {
    printf("getHost(%s)Failed\n", host);
#ifdef _WIN32
    WSACleanup();
#endif
    return 0;
  }
  struct in_addr *addr = &((struct sockaddr_in *)res->ai_addr)->sin_addr;
  printf("getHost(%s)(%s)\n", host, inet_ntoa(*addr));
  UINT32 ip =
      GET_IP_ADDR(addr); // 如果ip地址是1.2.3.4，那么这里存的的0x04030201
  freeaddrinfo(res);     // 释放地址信息
#ifdef _WIN32
  WSACleanup();
#endif
  return (ip << 24) | (((ip >> 8) & 0xff) << 16) | (((ip >> 16) & 0xff) << 8) |
         (ip >> 24);
}

// 连接到socket
int connect_socket_inner(socketHandle *handle) {
  UINT32 r;
#ifdef _WIN32
  WSADATA wsaData = handle->wsaData;
  r = WSAStartup(MAKEWORD(2, 2), &wsaData);
  if (r != 0) {
    printf("WSAStartup failed: %d\n", r);
    return 0;
  }
#endif
  handle->sock = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
  if (handle->sock == INVALID_SOCKET_FD) {
    printf("Socket creation failed: %ld\n", (long)SOCKET_ERRNO);
#ifdef _WIN32
    WSACleanup();
#endif
    return 0;
  }

  memset(&handle->hints, 0, sizeof(handle->hints));
  handle->hints.ai_family = AF_INET;       // IPv4
  handle->hints.ai_socktype = SOCK_STREAM; // 流套接字
  handle->hints.ai_protocol = IPPROTO_TCP; // TCP 协议
  // 解析主机名为 IP 地址
  r = getaddrinfo(handle->ip, handle->port, &handle->hints, &handle->res);
  if (r != 0) {
    printf("getaddrinfo failed: %d\n", r);
    CLOSE_SOCKET(handle->sock);
#ifdef _WIN32
    WSACleanup();
#endif
    return 0;
  }
  // 连接到服务器
  r = connect(handle->sock, handle->res->ai_addr, (int)handle->res->ai_addrlen);
  // 释放地址信息 (必须在 connect 之后)
  freeaddrinfo(handle->res);
  handle->res = NULL;
  if (r == SOCKET_ERROR_FD) {
    printf("Connection failed: %ld\n", (long)SOCKET_ERRNO);
    CLOSE_SOCKET(handle->sock);
#ifdef _WIN32
    WSACleanup();
#endif
    return 0;
  }
  return 1; // 连接成功
}

// 重定向ip与port
int redirect_socket_inner(socketHandle *handle) {
  UINT32 r;
  CLOSE_SOCKET(handle->sock);
  handle->sock = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
  if (handle->sock == INVALID_SOCKET_FD) {
    printf("Socket creation failed: %ld\n", (long)SOCKET_ERRNO);
    return 0;
  }

  memset(&handle->hints, 0, sizeof(handle->hints));
  handle->hints.ai_family = AF_INET;       // IPv4
  handle->hints.ai_socktype = SOCK_STREAM; // 流套接字
  handle->hints.ai_protocol = IPPROTO_TCP; // TCP 协议
  // 解析主机名为 IP 地址
  r = getaddrinfo(handle->ip, handle->port, &handle->hints, &handle->res);
  if (r != 0) {
    printf("getaddrinfo failed: %d\n", r);
    CLOSE_SOCKET(handle->sock);
    return 0;
  }
  // 连接到服务器
  r = connect(handle->sock, handle->res->ai_addr, (int)handle->res->ai_addrlen);
  // 释放地址信息 (必须在 connect 之后)
  freeaddrinfo(handle->res);
  handle->res = NULL;
  if (r == SOCKET_ERROR_FD) {
    printf("Connection failed: %ld\n", (long)SOCKET_ERRNO);
    CLOSE_SOCKET(handle->sock);
    return 0;
  }
  return 1;
}

/**
 * 返回已发送的字节数,-1表示失败
 */
int send_socket_inner(socketHandle *handle, int len) {
  int r = (int)send(handle->sock, handle->sendBuff, len, 0);
  if (r == SOCKET_ERROR_FD) {
    printf("send failed: %ld\n", (long)SOCKET_ERRNO);
    CLOSE_SOCKET(handle->sock);
    return r;
  }
  return r;
}

int receive_socket_inner(socketHandle *handle, int len) {
  return (int)recv(handle->sock, handle->revBuff, len, 0);
}

void close_socket_inner(socketHandle *handle) {
  // 关闭套接字
  CLOSE_SOCKET(handle->sock);
#ifdef _WIN32
  WSACleanup();
#endif
}