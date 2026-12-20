/* #985: a loopback listener the sandbox cases try to reach (Tests/bdj-host/xlet/SandboxProbe.java); its port, or 0. */
#include <netinet/in.h>
#include <sys/socket.h>
static int listen_loopback(void) {
    int s = socket(AF_INET, SOCK_STREAM, 0);
    struct sockaddr_in a = {.sin_len = sizeof a, .sin_family = AF_INET, .sin_addr.s_addr = htonl(INADDR_LOOPBACK)};
    socklen_t n = sizeof a;
    if (s < 0 || bind(s, (struct sockaddr *)&a, sizeof a) || listen(s, 4) || getsockname(s, (struct sockaddr *)&a, &n)) return 0;
    return ntohs(a.sin_port);
}
