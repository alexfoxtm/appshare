#include "ApprovalXPC.h"
#include "../pam_appshare/approval_codec.h"
#include "../pam_appshare/approval_verify.h"

#include <dispatch/dispatch.h>
#include <pthread.h>
#include <stdio.h>
#include <mach/message.h>
#include <string.h>
#include <xpc/xpc.h>

/* Exported by libxpc. The current SDK header no longer declares it. Read it only after a message arrives. */
extern void xpc_connection_get_audit_token(xpc_connection_t connection, audit_token_t *token);

static pthread_mutex_t hosts_lock = PTHREAD_MUTEX_INITIALIZER;
static xpc_connection_t hosts[8];
static int host_count = 0;
static int live_connections = 0;
static xpc_connection_t client_conn = NULL;
static approval_phone_fn client_fn = NULL;
static void *client_ctx = NULL;

static int host_total(void) {
    pthread_mutex_lock(&hosts_lock);
    int n = host_count;
    pthread_mutex_unlock(&hosts_lock);
    return n;
}

/* A peer is remembered once. A second check-in must not fill the table with the same connection. */
static void remember_host(xpc_connection_t peer) {
    pthread_mutex_lock(&hosts_lock);
    for (int i = 0; i < host_count; i++) {
        if (hosts[i] == peer) {
            pthread_mutex_unlock(&hosts_lock);
            return;
        }
    }
    if (host_count < 8) {
        xpc_retain(peer);
        hosts[host_count++] = peer;
    }
    pthread_mutex_unlock(&hosts_lock);
}

static void forget_host(xpc_connection_t peer) {
    pthread_mutex_lock(&hosts_lock);
    for (int i = 0; i < host_count; i++) {
        if (hosts[i] == peer) {
            xpc_release(hosts[i]);
            hosts[i] = hosts[--host_count];
            break;
        }
    }
    pthread_mutex_unlock(&hosts_lock);
}

static void forward_to_hosts(const uint8_t *frame, size_t length) {
    pthread_mutex_lock(&hosts_lock);
    for (int i = 0; i < host_count; i++) {
        xpc_object_t msg = xpc_dictionary_create(NULL, NULL, 0);
        xpc_dictionary_set_uint64(msg, "op", 1);
        xpc_dictionary_set_data(msg, "frame", frame, length);
        xpc_connection_send_message(hosts[i], msg);
        xpc_release(msg);
    }
    pthread_mutex_unlock(&hosts_lock);
}

static void send_status(xpc_connection_t peer, xpc_object_t reply, int status, const uint8_t *bytes, size_t length) {
    xpc_dictionary_set_uint64(reply, "status", (uint64_t)status);
    if (bytes != NULL && length > 0) xpc_dictionary_set_data(reply, "frame", bytes, length);
    xpc_connection_send_message(peer, reply);
}

/* sudo or SillHost. AND binds tighter than OR; the parentheses keep that. */
static const char *listener_requirement(void) {
    static char text[2048];
    static int ready = 0;
    if (!ready) {
        int n = snprintf(text, sizeof text, "(%s) or (%s)",
                         approval_sudo_requirement(), approval_host_requirement());
        if (n < 0 || (size_t)n >= sizeof text) return NULL;
        ready = 1;
    }
    return text;
}

static int require_peer(xpc_connection_t conn, const char *requirement) {
    if (conn == NULL || requirement == NULL) return -1;
    return xpc_connection_set_peer_code_signing_requirement(conn, requirement);
}

/* Op 0 is the host check-in. It is a request, so the daemon's reply port exists and host_count can move. */
static void host_checkin(xpc_connection_t conn) {
    if (conn == NULL) return;
    xpc_object_t msg = xpc_dictionary_create(NULL, NULL, 0);
    xpc_dictionary_set_uint64(msg, "op", 0);
    xpc_connection_send_message_with_reply(conn, msg, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^(xpc_object_t event) {
        (void)event;
    });
    xpc_release(msg);
}

void approval_host_start(approval_phone_fn on_frame, void *context) {
    client_fn = on_frame;
    client_ctx = context;
    xpc_connection_t conn = xpc_connection_create_mach_service("dev.appshare.mac.approval", NULL, 0);
    if (conn == NULL) return;
    if (require_peer(conn, approval_daemon_requirement()) != 0) {
        xpc_connection_cancel(conn);
        xpc_release(conn);
        return;
    }
    client_conn = conn;
    xpc_connection_set_event_handler(conn, ^(xpc_object_t event) {
        if (xpc_get_type(event) == XPC_TYPE_ERROR) {
            if (event == XPC_ERROR_CONNECTION_INTERRUPTED) host_checkin(conn);
            return;
        }
        if (xpc_get_type(event) != XPC_TYPE_DICTIONARY) return;
        size_t length = 0;
        const void *bytes = xpc_dictionary_get_data(event, "frame", &length);
        if (bytes != NULL && client_fn != NULL && length > 0 && length <= 12288) {
            client_fn(bytes, length, client_ctx);
        }
    });
    xpc_connection_resume(conn);
    host_checkin(conn);
}

void approval_host_send(const uint8_t *frame, size_t length) {
    if (client_conn == NULL || frame == NULL || length == 0 || length > 12288) return;
    xpc_object_t msg = xpc_dictionary_create(NULL, NULL, 0);
    xpc_dictionary_set_uint64(msg, "op", 3);
    xpc_dictionary_set_data(msg, "frame", frame, length);
    /* A reply makes xpc_dictionary_create_reply non-NULL on the daemon, so on_phone runs. */
    xpc_connection_send_message_with_reply(client_conn, msg, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^(xpc_object_t event) {
        (void)event;
    });
    xpc_release(msg);
}

void approval_xpc_serve(approval_sudo_fn on_sudo, approval_phone_fn on_phone, void *context) {
    const char *accepted = listener_requirement();
    if (accepted == NULL) return;
    xpc_connection_t listener = xpc_connection_create_mach_service("dev.appshare.mac.approval", NULL,
                                                                   XPC_CONNECTION_MACH_SERVICE_LISTENER);
    if (listener == NULL) return;
    xpc_connection_set_event_handler(listener, ^(xpc_object_t event) {
        if (xpc_get_type(event) != XPC_TYPE_CONNECTION) return;
        xpc_connection_t peer = (xpc_connection_t)event;
        /* The requirement is set before resume. The audit token is not read here: it is empty until a message. */
        if (require_peer(peer, accepted) != 0) {
            xpc_connection_cancel(peer);
            return;
        }
        pthread_mutex_lock(&hosts_lock);
        live_connections++;
        pthread_mutex_unlock(&hosts_lock);
        xpc_connection_set_event_handler(peer, ^(xpc_object_t msg) {
            if (xpc_get_type(msg) == XPC_TYPE_ERROR) {
                forget_host(peer);
                pthread_mutex_lock(&hosts_lock);
                if (live_connections > 0) live_connections--;
                pthread_mutex_unlock(&hosts_lock);
                return;
            }
            if (xpc_get_type(msg) != XPC_TYPE_DICTIONARY) return;
            xpc_object_t reply = xpc_dictionary_create_reply(msg);
            audit_token_t token;
            memset(&token, 0, sizeof token);
            xpc_connection_get_audit_token(peer, &token);
            int sudo_ok = approval_peer_matches_token(&token, sizeof token, approval_sudo_requirement());
            int host_ok = !sudo_ok && approval_peer_matches_token(&token, sizeof token, approval_host_requirement());
            if (!sudo_ok && !host_ok) {
                if (reply != NULL) xpc_release(reply);
                xpc_connection_cancel(peer);
                return;
            }
            size_t length = 0;
            const void *bytes = xpc_dictionary_get_data(msg, "frame", &length);
            uint64_t op = xpc_dictionary_get_uint64(msg, "op");
            if (host_ok) {
                remember_host(peer);
                /* Reach the phone handler even when this message has no reply object. */
                if (op != 0 && bytes != NULL && on_phone != NULL && length > 0 && length <= 12288) {
                    on_phone(bytes, length, context);
                }
                if (reply != NULL) {
                    send_status(peer, reply, 2, NULL, 0);
                    xpc_release(reply);
                }
                return;
            }
            if (reply == NULL) return;
            int status = 0;
            uint8_t signature[128];
            size_t signature_len = 0;
            if (on_sudo != NULL && bytes != NULL) {
                on_sudo(op, bytes, length, host_total(), context, &status, signature, &signature_len);
            }
            if (op == 1 && status == 2 && bytes != NULL) forward_to_hosts(bytes, length);
            send_status(peer, reply, status, signature_len ? signature : NULL, signature_len);
            xpc_release(reply);
        });
        xpc_connection_resume(peer);
    });
    xpc_connection_resume(listener);
    __block void (^arm)(void) = NULL;
    arm = ^{
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            pthread_mutex_lock(&hosts_lock);
            int quiet = live_connections == 0;
            pthread_mutex_unlock(&hosts_lock);
            if (quiet) exit(0);
            arm();
        });
    };
    arm();
    dispatch_main();
}
