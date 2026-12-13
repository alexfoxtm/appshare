#ifndef APPSHARE_NETWORK_H
#define APPSHARE_NETWORK_H

char *appshare_net_call(const char *request);
void appshare_net_free(char *reply);

#endif
