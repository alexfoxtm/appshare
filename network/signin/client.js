import ARDAuth from './ard-auth.js';
import { LockScreenView } from './lock-screen.js';

const maxChunk = 64 * 1024;
const maxPending = 4 * maxChunk;
const maxEncodedChunk = 4 * Math.ceil(maxChunk / 3);

function post(type, body = {}) {
    const message = { type, ...body };
    const apple = window.webkit?.messageHandlers?.appshareSignIn;
    if (apple) {
        apple.postMessage(message);
    } else {
        window.AppShareSignIn.postMessage(JSON.stringify(message));
    }
}

const element = id => document.getElementById(id);
const status = element('status');
const form = element('credentials');
const validation = element('validation');
const accountDisplay = element('account-display');
const account = element('account');
const usernameField = element('username-field');
const username = element('username');
const password = element('password');
const waiting = element('pending-actions');
const encoder = new TextEncoder();
// ignoreBOM keeps a leading U+FEFF; the Mac account name must not be rewritten.
const decoder = new TextDecoder('utf-8', { fatal: true, ignoreBOM: true });

let ended = false;
let inputNeeded = false;
let interactive = false;
let interactivePhase = false;
let accountName = null;
let lockScreen = null;
const maxInputBytes = 8;
const pending = [];
let pendingBytes = 0;
let inFlight = 0;

function flush() {
    if (ended || inFlight !== 0 || pending.length === 0) {
        return;
    }
    const bytes = pending.shift();
    inFlight = bytes.length;
    let binary = '';
    for (let offset = 0; offset < bytes.length; offset += 4096) {
        binary += String.fromCharCode(...bytes.subarray(offset, offset + 4096));
    }
    post('send', { data: btoa(binary) });
}

function send(bytes) {
    if (ended) {
        return;
    }
    if (pendingBytes + bytes.length > maxPending) {
        finish('bridgeOverload', 'error');
        return;
    }
    for (let offset = 0; offset < bytes.length; offset += maxChunk) {
        pending.push(bytes.subarray(offset, offset + maxChunk));
    }
    pendingBytes += bytes.length;
    flush();
}

const messages = new Map([
    ['unlocked', 'Your Mac is unlocked.'],
    ['locked', 'Your Mac is still locked. Sign in at the Mac to continue.'],
    ['cancelled', 'Sign-in cancelled.'],
    ['denied', 'Your Mac did not allow this sign-in.'],
    ['busy', 'A Mac sign-in is already in progress.'],
    ['closed', 'The sign-in connection ended.'],
    ['unsupportedSecurity', 'Your Mac did not offer Mac account authentication.'],
    ['authenticationFailed', 'Your Mac did not accept these credentials. Reopen sign-in to try again.'],
    ['timeout', 'The sign-in request expired. Reopen sign-in to try again.'],
    ['unavailable', 'Sign-in could not connect to your Mac.'],
]);

function acceptableAccount(name) {
    if (typeof name !== 'string' || name.length === 0 || /\p{Cc}/u.test(name)) {
        return false;
    }
    const bytes = encoder.encode(name);
    if (bytes.length < 1 || bytes.length > 63 || bytes.includes(0)) {
        return false;
    }
    try {
        return decoder.decode(bytes) === name;
    } catch {
        return false;
    }
}

function showManualAccount() {
    account.textContent = '';
    accountDisplay.hidden = true;
    username.value = '';
    username.disabled = false;
    username.required = true;
    usernameField.hidden = false;
    status.textContent = 'Use the account you sign in to on this Mac.';
}

function showSuppliedAccount() {
    username.value = '';
    username.disabled = true;
    username.required = false;
    usernameField.hidden = true;
    account.textContent = accountName;
    accountDisplay.hidden = false;
    status.textContent = 'Enter the password for this Mac account.';
}

function wipeAccount() {
    accountName = null;
    account.textContent = '';
    accountDisplay.hidden = true;
    username.value = '';
    password.value = '';
    username.disabled = false;
    username.required = true;
    usernameField.hidden = false;
}

function encodeBase64(bytes) {
    let binary = '';
    for (let offset = 0; offset < bytes.length; offset += 4096) {
        binary += String.fromCharCode(...bytes.subarray(offset, offset + 4096));
    }
    return btoa(binary);
}

function postManualInput(packets) {
    if (ended || !interactivePhase || packets.length === 0 ||
        packets.some(bytes => !(bytes instanceof Uint8Array) || !bytes.length || bytes.length > maxInputBytes)) {
        return false;
    }
    if (packets.length > 256) {
        finish('bridgeOverload', 'error');
        return false;
    }
    if (window.webkit?.messageHandlers?.appshareSignIn) {
        for (const bytes of packets) post('input', { data: encodeBase64(bytes) });
    } else {
        const batch = new Uint8Array(packets.reduce((n, bytes) => n + bytes.length, 0));
        let offset = 0;
        for (const bytes of packets) {
            batch.set(bytes, offset);
            offset += bytes.length;
        }
        post('inputBatch', { data: encodeBase64(batch) });
    }
    return true;
}

function destroyLockScreen() {
    interactivePhase = false;
    const view = lockScreen;
    lockScreen = null;
    if (!view) {
        return;
    }
    try {
        view.destroy();
    } catch {
        const container = element('lock-screen');
        container.hidden = true;
        container.replaceChildren();
    }
}

function openLockScreen() {
    if (ended || lockScreen || accountName === null) {
        return;
    }
    accountName = null;
    account.textContent = '';
    const container = element('lock-screen');
    try {
        lockScreen = new LockScreenView({
            container,
            send: postManualInput,
            close: () => finish('cancelled', 'close'),
        });
        interactivePhase = true;
        element('setup').hidden = true;
        lockScreen.show();
    } catch {
        destroyLockScreen();
        finish('unavailable', 'error');
    }
}

const auth = new ARDAuth({
    send,
    requestCredentials: () => {
        inputNeeded = true;
        if (accountName === null) {
            showManualAccount();
        } else {
            showSuppliedAccount();
        }
        form.hidden = false;
        waiting.hidden = true;
        if (accountName !== null) {
            password.focus();
        }
    },
    verified: () => {
        if (interactive) {
            openLockScreen();
            return;
        }
        status.textContent = 'Waiting for your Mac to unlock…';
    },
    fail: code => finish(code, 'error'),
});

function finish(code, notify) {
    if (ended) {
        return;
    }
    ended = true;
    inputNeeded = true;
    interactive = false;
    auth.close();
    pending.length = 0;
    pendingBytes = 0;
    inFlight = 0;
    destroyLockScreen();
    wipeAccount();
    form.reset();
    form.hidden = true;
    waiting.hidden = true;
    element('setup').hidden = false;
    status.textContent = messages.get(code) ?? 'The sign-in connection ended.';
    if (notify) {
        post(notify, { code });
    }
}

window.AppShareSignInReceive = encoded => {
    if (ended) {
        return;
    }
    try {
        if (typeof encoded !== 'string' || !encoded.length || encoded.length > maxEncodedChunk) {
            throw new Error('Invalid tunnel chunk');
        }
        const binary = atob(encoded);
        if (binary.length > maxChunk) {
            throw new Error('Invalid tunnel chunk');
        }
        const bytes = new Uint8Array(binary.length);
        for (let index = 0; index < binary.length; index += 1) {
            bytes[index] = binary.charCodeAt(index);
        }
        auth.receive(bytes);
    } catch {
        finish('invalidData', 'error');
    }
};

window.AppShareSignInSent = () => {
    if (ended || inFlight === 0) {
        return;
    }
    pendingBytes -= inFlight;
    inFlight = 0;
    try {
        flush();
    } catch {
        finish('unavailable', 'error');
    }
};

window.AppShareSignInClosed = code => finish(code);

window.AppShareSignInAccount = (name, interactiveMode = false) => {
    try {
        if (interactiveMode !== true && interactiveMode !== false) {
            return false;
        }
        if (name == null || ended || inputNeeded || accountName !== null || !acceptableAccount(name)) {
            return false;
        }
        accountName = name;
        interactive = interactiveMode;
        return true;
    } catch {
        return false;
    }
};

window.AppShareSignInPicture = encoded => {
    try {
        if (ended || !interactivePhase || !lockScreen) {
            return false;
        }
        return lockScreen.picture(encoded) === true;
    } catch {
        return false;
    }
};

for (const id of ['cancel-waiting', 'cancel-form']) {
    element(id).addEventListener('click', () => finish('cancelled', 'close'));
}
window.addEventListener('pagehide', () => finish('cancelled', 'close'));
document.addEventListener('visibilitychange', () => {
    if (document.hidden) {
        finish('cancelled', 'close');
    }
});
window.addEventListener('freeze', () => finish('cancelled', 'close'));
window.addEventListener('error', event => {
    event.preventDefault();
    finish('unavailable', 'error');
});
window.addEventListener('unhandledrejection', event => {
    event.preventDefault();
    finish('unavailable', 'error');
});

form.addEventListener('submit', event => {
    event.preventDefault();
    if (ended || form.hidden) {
        return;
    }
    const supplied = accountName;
    const nameBytes = encoder.encode(supplied === null ? username.value : supplied);
    const passwordBytes = encoder.encode(password.value);
    const invalidName = supplied === null && (!nameBytes.length || nameBytes.length > 63 || nameBytes.includes(0));
    const invalidPassword = !passwordBytes.length || passwordBytes.length > 63 || passwordBytes.includes(0);
    if (invalidName || invalidPassword) {
        nameBytes.fill(0);
        passwordBytes.fill(0);
        validation.textContent = supplied === null
            ? 'Use a Mac user name and password of up to 63 UTF-8 bytes each.'
            : 'Use a Mac password of up to 63 UTF-8 bytes.';
        validation.hidden = false;
        (invalidName ? username : password).focus();
        return;
    }

    account.textContent = '';
    if (!interactive) {
        accountName = null;
    }
    form.reset();
    form.hidden = true;
    waiting.hidden = false;
    status.textContent = 'Signing in to your Mac…';
    auth.authenticate(nameBytes, passwordBytes);
    nameBytes.fill(0);
    passwordBytes.fill(0);
});
for (const event of ['copy', 'cut', 'paste', 'dragstart', 'drop', 'contextmenu']) {
    document.addEventListener(event, action => action.preventDefault());
}

if (!window.isSecureContext || !window.crypto?.subtle) {
    finish('unavailable', 'error');
} else {
    post('ready');
}
