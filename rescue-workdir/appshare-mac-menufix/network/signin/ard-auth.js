/*
 * Apple ARD account authentication adapted from noVNC core/rfb.js (v1.7.0).
 * Copyright (C) 2020 The noVNC authors
 * Licensed under MPL 2.0 (see THIRD_PARTY_NOTICES.txt)
 */

import { AESECBCipher } from './noVNC/core/crypto/aes.js';
import { DHCipher } from './noVNC/core/crypto/dh.js';
import { MD5 } from './noVNC/core/crypto/md5.js';

const rfbVersion = 'RFB 003.008\n';
const appleVersion = 'RFB 003.889\n';
const ardSecurity = 30;
const maxKeyLength = 512;
const maxBuffered = 2 * maxKeyLength + 256 + 32;

export default class ARDAuth {
    #state = 'version';
    #buffer = new Uint8Array(0);
    #challenge;

    constructor({ send, requestCredentials, verified, fail }) {
        this.send = send;
        this.requestCredentials = requestCredentials;
        this.verified = verified;
        this.fail = fail;
    }

    receive(bytes) {
        if (this.#state === 'finished') {
            return;
        }
        if (this.#state === 'credentials' || this.#state === 'authenticating' ||
            this.#buffer.length + bytes.length > maxBuffered) {
            this.fail('invalidData');
            return;
        }

        const buffer = new Uint8Array(this.#buffer.length + bytes.length);
        buffer.set(this.#buffer);
        buffer.set(bytes, this.#buffer.length);
        this.#buffer = buffer;

        while (this.#parse()) {
            // Several handshake messages may arrive in the same tunnel chunk.
        }
    }

    #take(count) {
        const part = this.#buffer.subarray(0, count);
        this.#buffer = this.#buffer.subarray(count);
        return part;
    }

    #parse() {
        switch (this.#state) {
            case 'version': {
                if (this.#buffer.length < rfbVersion.length) {
                    return false;
                }
                const version = String.fromCharCode(...this.#take(rfbVersion.length));
                if (version !== appleVersion && version !== rfbVersion) {
                    this.fail('unsupportedSecurity');
                    return false;
                }
                this.#state = 'security';
                this.send(new TextEncoder().encode(rfbVersion));
                return true;
            }
            case 'security': {
                if (!this.#buffer.length || this.#buffer.length <= this.#buffer[0]) {
                    return false;
                }
                const types = this.#take(this.#buffer[0] + 1).subarray(1);
                if (!types.includes(ardSecurity)) {
                    this.fail('unsupportedSecurity');
                    return false;
                }
                this.#state = 'challenge';
                this.send(Uint8Array.of(ardSecurity));
                return true;
            }
            case 'challenge': {
                if (this.#buffer.length < 4) {
                    return false;
                }
                const length = (this.#buffer[2] << 8) | this.#buffer[3];
                if (length < 16 || length > maxKeyLength) {
                    this.fail('invalidData');
                    return false;
                }
                if (this.#buffer.length < 4 + 2 * length) {
                    return false;
                }
                const header = this.#take(4);
                this.#challenge = {
                    generator: header.subarray(0, 2),
                    prime: this.#take(length),
                    serverPublicKey: this.#take(length),
                };
                if (this.#buffer.length !== 0) {
                    this.fail('invalidData');
                    return false;
                }
                this.#state = 'credentials';
                this.requestCredentials();
                return false;
            }
            case 'result':
                if (this.#buffer.length < 4) {
                    return false;
                }
                if (this.#take(4).some(byte => byte !== 0)) {
                    this.fail('authenticationFailed');
                } else {
                    this.close();
                    // ARD verification is distinct from the console lock state.
                    // Do not send ClientInit or process framebuffer messages.
                    this.verified();
                }
                return false;
            default:
                return false;
        }
    }

    async authenticate(username, password) {
        if (this.#state !== 'credentials') {
            return;
        }
        this.#state = 'authenticating';
        const { generator, prime, serverPublicKey } = this.#challenge;
        this.#challenge = undefined;

        // Apple ARD credential encoding as implemented by noVNC 1.7.0.
        const credentials = window.crypto.getRandomValues(new Uint8Array(128));
        credentials.set(username);
        credentials[username.length] = 0;
        credentials.set(password, 64);
        credentials[64 + password.length] = 0;
        username.fill(0);
        password.fill(0);

        try {
            const keyPair = DHCipher.generateKey({ g: generator, p: prime }, false);
            const sharedKey = keyPair.privateKey.deriveBits({ public: serverPublicKey }, prime.length * 8);
            const key = await MD5(sharedKey);
            sharedKey.fill(0);
            const cipher = await AESECBCipher.importKey(key, { name: 'AES-ECB' }, false, ['encrypt']);
            key.fill(0);
            const encrypted = await cipher.encrypt({ name: 'AES-ECB' }, credentials);
            if (this.#state === 'authenticating') {
                const response = new Uint8Array(encrypted.length + prime.length);
                response.set(encrypted);
                response.set(keyPair.publicKey.exportKey(), encrypted.length);
                this.#state = 'result';
                this.send(response);
                this.#parse();
            }
        } catch {
            if (this.#state !== 'finished') {
                this.fail('unavailable');
            }
        } finally {
            credentials.fill(0);
        }
    }

    close() {
        this.#state = 'finished';
        this.#buffer = new Uint8Array(0);
        this.#challenge = undefined;
    }
}
