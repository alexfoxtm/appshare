const maxJpegBytes = 256 * 1024;
const maxEncodedJpeg = 4 * Math.ceil(maxJpegBytes / 3);
const maxImageEdge = 4096;
const maxImagePixels = 12 * 1024 * 1024;
// A local edit target for IMEs that delete surrounding text instead of sending Backspace.
const editMarker = '\ufeff';

const controlKeys = new Map([
    ['Backspace', 0xff08], ['Tab', 0xff09], ['Enter', 0xff0d], ['Escape', 0xff1b],
    ['Home', 0xff50], ['ArrowLeft', 0xff51], ['ArrowUp', 0xff52], ['ArrowRight', 0xff53],
    ['ArrowDown', 0xff54], ['End', 0xff57], ['Delete', 0xffff],
]);
const inputKeys = new Map([
    ['deleteContentBackward', 0xff08], ['deleteContentForward', 0xffff],
    ['insertLineBreak', 0xff0d], ['insertParagraph', 0xff0d],
]);

function jpegFrame(encoded) {
    if (typeof encoded !== 'string' || encoded.length > maxEncodedJpeg ||
        encoded.length % 4 !== 0 || !/^[A-Za-z0-9+/]+={0,2}$/.test(encoded)) {
        return null;
    }
    const binary = atob(encoded);
    if (binary.length > maxJpegBytes) {
        return null;
    }
    const bytes = Uint8Array.from(binary, byte => byte.charCodeAt(0));
    const end = bytes.length - 2;
    if (bytes[0] !== 0xff || bytes[1] !== 0xd8 || bytes[end] !== 0xff ||
        bytes[end + 1] !== 0xd9) {
        return null;
    }
    const data = new DataView(bytes.buffer);
    let dimensions;
    // Check the coded size before the browser allocates a decoded image.
    for (let offset = 2; offset + 4 <= end;) {
        if (bytes[offset++] !== 0xff) {
            return null;
        }
        while (bytes[offset] === 0xff) {
            offset++;
        }
        const marker = bytes[offset++];
        if (offset + 2 > end || marker === 0x00 || marker === 0xd8 || marker === 0xd9) {
            return null;
        }
        const length = data.getUint16(offset);
        if (length < 2 || offset + length > end) {
            return null;
        }
        if (marker === 0xc0 || marker === 0xc1 || marker === 0xc2) {
            if (dimensions || length < 11 || bytes[offset + 2] !== 8 ||
                length !== 8 + 3 * bytes[offset + 7]) {
                return null;
            }
            const height = data.getUint16(offset + 3);
            const width = data.getUint16(offset + 5);
            if (width === 0 || height === 0 || width > maxImageEdge ||
                height > maxImageEdge || width * height > maxImagePixels) {
                return null;
            }
            dimensions = { width, height };
        } else if (marker >= 0xc0 && marker <= 0xcf && marker !== 0xc4) {
            return null;
        }
        if (marker === 0xda) {
            return dimensions ? { bytes, ...dimensions } : null;
        }
        offset += length;
    }
    return null;
}

function textKey(character) {
    const code = character.codePointAt(0);
    if ((code >= 0x20 && code <= 0x7e) || (code >= 0xa0 && code <= 0xff)) {
        return code;
    }
    if (code >= 0x100 && (code < 0xd800 || code > 0xdfff)) {
        return 0x01000000 + code;
    }
    return null;
}

function keyPacket(key, down) {
    const packet = new Uint8Array([4, down, 0, 0, 0, 0, 0, 0]);
    new DataView(packet.buffer).setUint32(4, key);
    return packet;
}

function pointerPacket({ x, y }, mask) {
    const packet = new Uint8Array([5, mask, 0, 0, 0, 0]);
    const coordinates = new DataView(packet.buffer);
    coordinates.setUint16(2, x);
    coordinates.setUint16(4, y);
    return packet;
}

function element(document, tag, className, contents) {
    const node = document.createElement(tag);
    node.className = className;
    if (contents) {
        node.textContent = contents;
    }
    return node;
}

export class LockScreenView {
    constructor({ container, send, close }) {
        this.container = container;
        this.send = send;
        this.close = close;
        this.active = false;
        this.closed = false;
        this.listeners = new AbortController();
    }

    show() {
        if (this.active || this.closed) {
            return;
        }
        this.active = true;
        const document = this.container.ownerDocument;
        const header = element(document, 'header', 'lock-screen-header');
        const title = element(document, 'h1', 'lock-screen-title', 'Mac Lock Screen');
        const actions = element(document, 'div', 'lock-screen-actions');
        const keyboard = element(document, 'button', '', 'Keyboard');
        const enter = element(document, 'button', '', 'Return');
        const close = element(document, 'button', '', 'Close');
        for (const button of [keyboard, enter, close]) {
            button.type = 'button';
        }
        keyboard.disabled = true;
        enter.disabled = true;
        this.inputControls = [keyboard, enter];
        this.stage = element(document, 'div', 'lock-screen-stage');
        const message = element(document, 'p', 'lock-screen-message', 'Waiting for your Mac’s Lock Screen…');
        message.setAttribute('role', 'status');
        this.stage.append(message);
        this.input = element(document, 'input', 'lock-screen-input');
        this.input.type = 'password';
        this.input.hidden = true;
        this.input.setAttribute('aria-label', 'Type on the Mac Lock Screen');
        this.input.setAttribute('autocomplete', 'off');
        this.input.setAttribute('autocapitalize', 'none');
        this.input.setAttribute('autocorrect', 'off');
        this.input.setAttribute('enterkeyhint', 'go');
        this.input.spellcheck = false;
        actions.append(keyboard, enter, close);
        header.append(title, actions);
        this.container.replaceChildren(header, this.stage, this.input);
        this.container.hidden = false;

        this.listen(keyboard, 'click', () => this.focusInput(true));
        this.listen(enter, 'click', () => this.press(controlKeys.get('Enter')));
        this.listen(close, 'click', () => {
            this.destroy();
            this.close();
        });
        this.listen(this.input, 'keydown', event => {
            if (event.isComposing || event.keyCode === 229) {
                return;
            }
            if (this.composing) {
                this.clearInput();
                this.restoreInput();
            }
            const key = controlKeys.get(event.key);
            if (key && !event.ctrlKey && !event.metaKey && !event.altKey &&
                !(event.key === 'Tab' && event.shiftKey)) {
                event.preventDefault();
                this.press(key);
            }
        });
        this.listen(this.input, 'focus', () => this.restoreInput());
        this.listen(this.input, 'compositionstart', () => {
            this.composing = true;
            this.compositionText = null;
            this.compositionTail = false;
        });
        this.input.addEventListener('compositionend', event => {
            // Blink marks this event untrusted even for the system IME. Its text must
            // match the latest trusted composition edit before it can be forwarded.
            if (!this.active || !this.composing || this.input.ownerDocument.activeElement !== this.input ||
                (!event.isTrusted && event.data && event.data !== this.compositionText)) {
                return;
            }
            this.composing = false;
            this.compositionText = null;
            this.restoreInput();
            this.type(event.data);
            if (!this.active) {
                return;
            }
            // Some engines deliver a final input event after compositionend.
            this.compositionTail = true;
            clearTimeout(this.compositionTimer);
            this.compositionTimer = setTimeout(() => { this.compositionTail = false; }, 0);
        }, { signal: this.listeners.signal });
        this.listen(this.input, 'beforeinput', event => {
            if (event.isComposing) {
                return;
            }
            const key = inputKeys.get(event.inputType);
            if (key) {
                event.preventDefault();
                this.press(key);
            }
        });
        this.listen(this.input, 'input', event => {
            if (event.isComposing || (this.composing && event.inputType === 'insertCompositionText')) {
                this.compositionText = event.data;
                return;
            }
            this.composing = false;
            this.compositionText = null;
            this.restoreInput();
            if (!this.compositionTail && event.inputType === 'insertText') {
                this.type(event.data);
            }
        });
        this.listen(this.input, 'blur', () => this.clearInput());
        for (const name of ['paste', 'drop', 'contextmenu']) {
            this.listen(this.input, name, event => event.preventDefault());
        }
        this.listen(this.stage, 'pointerdown', event => {
            if (!event.isPrimary || event.button !== 0 || !this.position(event)) {
                return;
            }
            event.preventDefault();
            this.tap = { id: event.pointerId, x: event.clientX, y: event.clientY };
            this.stage.setPointerCapture(event.pointerId);
        });
        this.listen(this.stage, 'pointermove', event => {
            if (this.tap?.id === event.pointerId && this.tapDistance(event) > 10) {
                this.tap = null;
            }
        });
        this.listen(this.stage, 'pointerup', event => {
            if (this.tap?.id !== event.pointerId || event.button !== 0) {
                return;
            }
            const isTap = this.tapDistance(event) <= 10;
            this.tap = null;
            const position = this.position(event);
            if (position && isTap) {
                this.send([pointerPacket(position, 1), pointerPacket(position, 0)]);
                if (this.active) {
                    this.focusInput();
                }
            }
        });
        for (const name of ['pointercancel', 'lostpointercapture']) {
            this.listen(this.stage, name, event => {
                if (this.tap?.id === event.pointerId) {
                    this.tap = null;
                }
            });
        }
        this.listen(this.stage, 'contextmenu', event => event.preventDefault());
    }

    listen(target, name, callback) {
        target.addEventListener(name, event => {
            if (this.active && event.isTrusted) {
                callback(event);
            }
        }, { signal: this.listeners.signal });
    }

    focusInput(reopen = false) {
        if (!this.active || !this.image?.isConnected) {
            return;
        }
        if (reopen && this.input.ownerDocument.activeElement === this.input) {
            this.clearInput();
            this.input.blur();
        }
        this.input.hidden = false;
        this.input.focus({ preventScroll: true });
    }

    clearInput() {
        this.composing = false;
        this.compositionText = null;
        this.compositionTail = false;
        clearTimeout(this.compositionTimer);
        this.input.value = '';
    }

    restoreInput() {
        this.input.value = editMarker;
        this.input.setSelectionRange(editMarker.length, editMarker.length);
    }

    tapDistance(event) {
        return Math.hypot(event.clientX - this.tap.x, event.clientY - this.tap.y);
    }

    position(event) {
        const bounds = this.image?.isConnected ? this.image.getBoundingClientRect() : null;
        if (!bounds || bounds.width === 0 || bounds.height === 0 ||
            event.clientX < bounds.left || event.clientX >= bounds.right ||
            event.clientY < bounds.top || event.clientY >= bounds.bottom) {
            return null;
        }
        return {
            x: Math.round(65535 * (event.clientX - bounds.left) / bounds.width),
            y: Math.round(65535 * (event.clientY - bounds.top) / bounds.height),
        };
    }

    press(key) {
        if (this.active && this.image?.isConnected) {
            this.send([keyPacket(key, 1), keyPacket(key, 0)]);
        }
    }

    type(text) {
        if (!this.active || !this.image?.isConnected) return;
        const packets = [];
        for (const character of text ?? '') {
            const key = textKey(character);
            if (key !== null) {
                packets.push(keyPacket(key, 1), keyPacket(key, 0));
                if (packets.length > 256) break;
            }
        }
        if (packets.length) this.send(packets);
    }

    picture(base64) {
        if (!this.active) {
            return false;
        }
        const frame = jpegFrame(base64);
        if (!frame) {
            return false;
        }
        this.pending = frame;
        if (!this.decoding) {
            void this.decodePicture();
        }
        return true;
    }

    async decodePicture() {
        while (this.active && this.pending) {
            const { bytes, width, height } = this.pending;
            this.pending = null;
            const image = element(this.container.ownerDocument, 'img', 'lock-screen-picture');
            image.alt = 'Mac Lock Screen';
            image.draggable = false;
            const url = URL.createObjectURL(new Blob([bytes], { type: 'image/jpeg' }));
            this.decoding = { image, url };
            image.src = url;
            try {
                await image.decode();
                if (this.active && image.naturalWidth === width && image.naturalHeight === height) {
                    this.image = image;
                    this.stage.replaceChildren(image);
                    for (const button of this.inputControls) {
                        button.disabled = false;
                    }
                    if (this.displayedUrl) {
                        URL.revokeObjectURL(this.displayedUrl);
                    }
                    this.displayedUrl = url;
                }
            } catch {
                // Keep the last decoded picture and let the next refresh recover.
            } finally {
                if (this.displayedUrl !== url) {
                    URL.revokeObjectURL(url);
                }
                this.decoding = null;
            }
        }
    }

    destroy() {
        if (this.closed) {
            return;
        }
        this.active = false;
        this.closed = true;
        this.listeners.abort();
        if (this.input) {
            this.clearInput();
            this.input.blur();
            this.input = null;
        }
        this.pending = null;
        this.tap = null;
        if (this.decoding) {
            this.decoding.image.removeAttribute('src');
            URL.revokeObjectURL(this.decoding.url);
            this.decoding = null;
        }
        if (this.displayedUrl) {
            this.image.removeAttribute('src');
            URL.revokeObjectURL(this.displayedUrl);
            this.displayedUrl = null;
        }
        this.image = null;
        this.stage?.replaceChildren();
        this.stage = null;
        this.inputControls = null;
        this.container.hidden = true;
        this.container.replaceChildren();
    }
}
