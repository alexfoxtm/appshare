const assert = require('node:assert/strict');
const { createDecipheriv, createHash, getDiffieHellman } = require('node:crypto');
const { readFileSync } = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');
const { pathToFileURL } = require('node:url');
const { chromium } = require(process.env.APP_SHARE_PLAYWRIGHT || 'playwright');

const localPage = path.join(__dirname, 'index.html');
const appOrigin = 'https://appassets.androidplatform.net/signin/index.html';

async function openPage(t, apple) {
    const browser = await chromium.launch({
        executablePath: process.env.APP_SHARE_CHROME || undefined,
        args: ['--host-resolver-rules=MAP * ~NOTFOUND'],
    });
    t.after(() => browser.close());

    const context = await browser.newContext({ viewport: { width: 390, height: 740 }, hasTouch: true });
    const extraRequests = [];
    await context.route(/https?:/, route => {
        if (!apple && route.request().url() === appOrigin && route.request().isNavigationRequest()) {
            return route.fulfill({ path: localPage, contentType: 'text/html' });
        }
        extraRequests.push(route.request().url());
        return route.abort();
    });
    await context.addInitScript(appleBridge => {
        window.fixtureMessages = [];
        if (appleBridge) {
            window.webkit = { messageHandlers: {
                appshareSignIn: { postMessage: message => window.fixtureMessages.push(message) },
            } };
        } else {
            window.AppShareSignIn = { postMessage: json => window.fixtureMessages.push(JSON.parse(json)) };
        }
    }, apple);
    const page = await context.newPage();
    await page.goto(apple ? pathToFileURL(localPage).href : appOrigin);
    await page.waitForFunction(() => window.fixtureMessages.length > 0);
    assert.deepEqual(await page.evaluate(() => window.fixtureMessages), [{ type: 'ready' }]);
    t.after(() => assert.equal(extraRequests.length, 0));
    return page;
}

function deliver(page, bytes) {
    return page.evaluate(data => window.AppShareSignInReceive(data), bytes.toString('base64'));
}

function ack(page) {
    return page.evaluate(() => window.AppShareSignInSent());
}

async function nextMessage(page, index) {
    const message = await page.waitForFunction(index => window.fixtureMessages[index], index);
    return message.jsonValue();
}

test('negotiates ARD, clears credentials, and waits for native console status', async t => {
    const page = await openPage(t, true);
    const version = Buffer.from('RFB 003.889\n');
    await deliver(page, version.subarray(0, 7));
    await deliver(page, version.subarray(7));
    assert.deepEqual(await nextMessage(page, 1), {
        type: 'send', data: Buffer.from('RFB 003.008\n').toString('base64'),
    });

    await deliver(page, Buffer.from([3, 1, 2, 30]));
    // Type 30 can be queued while the native bridge is still sending the version.
    assert.equal(await page.evaluate(() => window.fixtureMessages.length), 2);
    await ack(page);
    assert.deepEqual(await nextMessage(page, 2), { type: 'send', data: 'Hg==' });
    await ack(page);

    const fixtureDH = getDiffieHellman('modp2');
    const serverPublicKey = fixtureDH.generateKeys();
    const prime = fixtureDH.getPrime();
    const header = Buffer.alloc(4);
    header.writeUInt16BE(2);
    header.writeUInt16BE(prime.length, 2);
    const challenge = Buffer.concat([
        header, prime, Buffer.alloc(prime.length - serverPublicKey.length), serverPublicKey,
    ]);
    await deliver(page, challenge.subarray(0, 5));
    await deliver(page, challenge.subarray(5));
    await page.locator('#credentials').waitFor({ state: 'visible' });

    if (process.env.APP_SHARE_SIGNIN_SCREENSHOTS) {
        for (const [width, height] of [[360, 740], [673, 790], [1376, 1032]]) {
            await page.setViewportSize({ width, height });
            await page.evaluate(() => new Promise(resolve => {
                requestAnimationFrame(() => requestAnimationFrame(resolve));
            }));
            await page.screenshot({
                path: path.join(process.env.APP_SHARE_SIGNIN_SCREENSHOTS, 'signin-' + width + '.png'),
            });
        }
    }

    const fixtureUsername = 'fixture-user';
    const fixturePassword = 'fixture-åß';
    await page.locator('#username').fill(fixtureUsername);
    await page.getByLabel('Mac password').fill(fixturePassword);
    await page.getByRole('button', { name: 'Sign in' }).click();
    const response = await nextMessage(page, 3);
    assert.equal(response.type, 'send');
    const wire = Buffer.from(response.data, 'base64');
    assert.equal(wire.length, 128 + prime.length);
    assert.equal(wire.includes(Buffer.from(fixturePassword)), false);
    const shared = fixtureDH.computeSecret(wire.subarray(128));
    const decipher = createDecipheriv('aes-128-ecb', createHash('md5').update(shared).digest(), null);
    decipher.setAutoPadding(false);
    const credentials = Buffer.concat([decipher.update(wire.subarray(0, 128)), decipher.final()]);
    const parseField = offset => {
        const field = credentials.subarray(offset, offset + 64);
        return field.subarray(0, field.indexOf(0)).toString();
    };
    assert.ok(parseField(0) === fixtureUsername && parseField(64) === fixturePassword,
        'Synthetic ARD credential proof differs from the fixture');
    credentials.fill(0);
    assert.equal(await page.locator('#username').inputValue(), '');
    assert.equal(await page.locator('#password').inputValue(), '');

    await ack(page);
    await deliver(page, Buffer.alloc(4));
    assert.equal(await page.getByRole('status').textContent(), 'Waiting for your Mac to unlock…');
    assert.equal(await page.evaluate(() => window.fixtureMessages.length), 4,
        'The client must stop before ClientInit');
    await page.evaluate(() => window.AppShareSignInClosed('locked'));
    assert.match(await page.getByRole('status').textContent(), /still locked/);
});

function challengeSession() {
    const fixtureDH = getDiffieHellman('modp2');
    const serverPublicKey = fixtureDH.generateKeys();
    const prime = fixtureDH.getPrime();
    const header = Buffer.alloc(4);
    header.writeUInt16BE(2);
    header.writeUInt16BE(prime.length, 2);
    const challenge = Buffer.concat([
        header, prime, Buffer.alloc(prime.length - serverPublicKey.length), serverPublicKey,
    ]);
    return { fixtureDH, prime, challenge };
}

async function negotiate(page) {
    const version = Buffer.from('RFB 003.889\n');
    await deliver(page, version.subarray(0, 7));
    await deliver(page, version.subarray(7));
    assert.equal((await nextMessage(page, 1)).type, 'send');
    await deliver(page, Buffer.from([3, 1, 2, 30]));
    await ack(page);
    assert.deepEqual(await nextMessage(page, 2), { type: 'send', data: 'Hg==' });
    await ack(page);
    const session = challengeSession();
    await deliver(page, session.challenge.subarray(0, 5));
    await deliver(page, session.challenge.subarray(5));
    await page.locator('#credentials').waitFor({ state: 'visible' });
    return session;
}

async function watchFormOpen(page) {
    const installed = await page.evaluate(() => {
        const descriptor = Object.getOwnPropertyDescriptor(HTMLElement.prototype, 'hidden');
        if (!descriptor || !descriptor.set || !descriptor.configurable) {
            return false;
        }
        window.usernameVisibleWhenFormShown = null;
        Object.defineProperty(HTMLElement.prototype, 'hidden', {
            configurable: true,
            enumerable: descriptor.enumerable,
            get() {
                return descriptor.get.call(this);
            },
            set(value) {
                descriptor.set.call(this, value);
                if (this.id === 'credentials' && value === false) {
                    const field = document.getElementById('username-field');
                    const input = document.getElementById('username');
                    window.usernameVisibleWhenFormShown = !field.hidden && !input.disabled;
                }
            },
        });
        return true;
    });
    assert.equal(installed, true);
}

function credentialProof(session, wire, fixtureUsername, fixturePassword) {
    assert.equal(wire.includes(Buffer.from(fixturePassword)), false);
    assert.equal(wire.includes(Buffer.from(fixtureUsername)), false);
    const shared = session.fixtureDH.computeSecret(wire.subarray(128));
    const decipher = createDecipheriv('aes-128-ecb', createHash('md5').update(shared).digest(), null);
    decipher.setAutoPadding(false);
    const credentials = Buffer.concat([decipher.update(wire.subarray(0, 128)), decipher.final()]);
    const parseField = offset => {
        const field = credentials.subarray(offset, offset + 64);
        return field.subarray(0, field.indexOf(0)).toString();
    };
    const matches = parseField(0) === fixtureUsername && parseField(64) === fixturePassword;
    credentials.fill(0);
    assert.equal(matches, true);
}

async function quietPage(page) {
    const logs = [];
    page.on('console', message => logs.push(message.text()));
    page.on('pageerror', error => logs.push(String(error)));
    return logs;
}

test('shows a supplied account as inert text and proves that password only', async t => {
    const page = await openPage(t, true);
    const logs = await quietPage(page);
    const fixtureUsername = '\uFEFFfixture-å';
    const fixturePassword = 'fixture-ß';

    assert.equal(await page.evaluate(name => window.AppShareSignInAccount(name), ''), false);
    assert.equal(await page.evaluate(name => window.AppShareSignInAccount(name), 'x'.repeat(64)), false);
    assert.equal(await page.evaluate(name => window.AppShareSignInAccount(name), 'fixture\u0000'), false);
    assert.equal(await page.evaluate(name => window.AppShareSignInAccount(name), 'fixture\n'), false);
    assert.equal(await page.evaluate(name => window.AppShareSignInAccount(name), 'fixture\u007f'), false);
    assert.equal(await page.evaluate(name => window.AppShareSignInAccount(name), 'fixture\u009f'), false);
    assert.equal(await page.evaluate(() => window.AppShareSignInAccount(null)), false);
    assert.equal(await page.evaluate(() => window.AppShareSignInAccount(null, true)), false);
    assert.equal(await page.evaluate(name => window.AppShareSignInAccount(name, 1), 'fixture-user'), false);
    assert.equal(await page.evaluate(name => window.AppShareSignInAccount(name, 'true'), 'fixture-user'), false);
    assert.equal(await page.evaluate(() => document.getElementById('account').textContent), '');

    const accepted = await page.evaluate(name => window.AppShareSignInAccount(name), fixtureUsername);
    assert.equal(accepted, true);
    assert.equal(await page.evaluate(name => window.AppShareSignInAccount(name), fixtureUsername), false);
    assert.equal(await page.evaluate(name => window.AppShareSignInAccount(name), 'other-user'), false);
    assert.equal(await page.locator('#credentials').isVisible(), false);
    assert.equal(await page.locator('#username-field').isVisible(), false);

    await watchFormOpen(page);
    const session = await negotiate(page);
    assert.equal(await page.evaluate(() => window.usernameVisibleWhenFormShown), false);
    assert.equal(await page.locator('#username-field').isVisible(), false);
    assert.equal(await page.locator('#username').isDisabled(), true);
    assert.equal(await page.locator('#account-display').isVisible(), true);
    assert.equal(await page.locator('#account').getAttribute('aria-labelledby'), 'account-caption');
    assert.equal(await page.evaluate(name => {
        const text = document.getElementById('account').textContent;
        return text === name && text.charCodeAt(0) === 0xFEFF && text.length === name.length;
    }, fixtureUsername), true);
    assert.equal(await page.evaluate(() => document.getElementById('account').childElementCount), 0);
    assert.equal(await page.evaluate(() => document.activeElement.id), 'password');
    assert.equal(await page.getByRole('textbox', { name: 'Mac user name' }).count(), 0);

    await page.evaluate(() => {
        document.getElementById('password').value = 'å'.repeat(32);
    });
    await page.getByRole('button', { name: 'Sign in' }).click();
    assert.equal(await page.locator('#validation').isVisible(), true);
    assert.equal(await page.evaluate(name => {
        const text = document.getElementById('account').textContent;
        return text === name && text.charCodeAt(0) === 0xFEFF && text.length === name.length;
    }, fixtureUsername), true);
    assert.equal(await page.evaluate(name => window.AppShareSignInAccount(name), 'other-user'), false);

    await page.locator('#password').fill(fixturePassword);
    await page.getByRole('button', { name: 'Sign in' }).click();
    const response = await nextMessage(page, 3);
    assert.equal(response.type, 'send');
    credentialProof(session, Buffer.from(response.data, 'base64'), fixtureUsername, fixturePassword);
    assert.equal(await page.locator('#password').inputValue(), '');
    assert.equal(await page.locator('#username').inputValue(), '');
    assert.equal(await page.locator('#account').textContent(), '');

    const posted = JSON.stringify(await page.evaluate(() => window.fixtureMessages));
    const storage = await page.evaluate(async () => ({
        local: localStorage.length,
        session: sessionStorage.length,
        cookie: document.cookie.length,
        href: location.href,
        attributes: [...document.querySelectorAll('*')].some(node => [...node.attributes].some(attribute => (
            attribute.value.includes('fixture-')
        ))),
    }));
    assert.equal(posted.includes(fixtureUsername), false);
    assert.equal(posted.includes(fixturePassword), false);
    assert.equal(storage.local, 0);
    assert.equal(storage.session, 0);
    assert.equal(storage.cookie, 0);
    assert.equal(storage.href.includes(fixtureUsername), false);
    assert.equal(storage.attributes, false);
    assert.equal(logs.some(line => line.includes(fixtureUsername) || line.includes(fixturePassword)), false);

    await ack(page);
    await deliver(page, Buffer.alloc(4));
    assert.equal(await page.getByRole('status').textContent(), 'Waiting for your Mac to unlock…');
    await page.evaluate(() => window.AppShareSignInClosed('locked'));
    assert.equal(await page.locator('#account').textContent(), '');
    assert.equal(await page.locator('#password').inputValue(), '');
    assert.equal(await page.locator('#lock-screen').isVisible(), false);
    assert.equal(await page.evaluate(() => window.AppShareSignInPicture('')), false);
    assert.equal(await page.evaluate(name => window.AppShareSignInAccount(name), fixtureUsername), false);
});

const lockScreenJpeg = '/9j/4AAQSkZJRgABAQAASABIAAD/4QBMRXhpZgAATU0AKgAAAAgAAYdpAAQAAAABAAAAGgAAAAAAA6ABAAMAAAABAAEAAKACAAQAAAABAAAAAaADAAQAAAABAAAAAQAAAAD/7QA4UGhvdG9zaG9wIDMuMAA4QklNBAQAAAAAAAA4QklNBCUAAAAAABDUHYzZjwCyBOmACZjs+EJ+/8AAEQgAAQABAwEiAAIRAQMRAf/EAB8AAAEFAQEBAQEBAAAAAAAAAAABAgMEBQYHCAkKC//EALUQAAIBAwMCBAMFBQQEAAABfQECAwAEEQUSITFBBhNRYQcicRQygZGhCCNCscEVUtHwJDNicoIJChYXGBkaJSYnKCkqNDU2Nzg5OkNERUZHSElKU1RVVldYWVpjZGVmZ2hpanN0dXZ3eHl6g4SFhoeIiYqSk5SVlpeYmZqio6Slpqeoqaqys7S1tre4ubrCw8TFxsfIycrS09TV1tfY2drh4uPk5ebn6Onq8fLz9PX29/j5+v/EAB8BAAMBAQEBAQEBAQEAAAAAAAABAgMEBQYHCAkKC//EALURAAIBAgQEAwQHBQQEAAECdwABAgMRBAUhMQYSQVEHYXETIjKBCBRCkaGxwQkjM1LwFWJy0QoWJDThJfEXGBkaJicoKSo1Njc4OTpDREVGR0hJSlNUVVZXWFlaY2RlZmdoaWpzdHV2d3h5eoKDhIWGh4iJipKTlJWWl5iZmqKjpKWmp6ipqrKztLW2t7i5usLDxMXGx8jJytLT1NXW19jZ2uLj5OXm5+jp6vLz9PX29/j5+v/bAEMAAgICAgICAwICAwUDAwMFBgUFBQUGCAYGBgYGCAoICAgICAgKCgoKCgoKCgwMDAwMDA4ODg4ODw8PDw8PDw8PD//bAEMBAgICBAQEBwQEBxALCQsQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEP/dAAQAAf/aAAwDAQACEQMRAD8A/fyiiigD/9k=';

test('Android keeps focus through picture updates and posts a whole IME commit in one ordered batch', async t => {
    const page = await openPage(t, false);
    assert.equal(await page.evaluate(() => window.AppShareSignInAccount('fixture-user', true)), true);
    await negotiate(page);
    await page.locator('#password').fill('fixture-only');
    await page.getByRole('button', { name: 'Sign in' }).click();
    await nextMessage(page, 3);
    await ack(page);
    await deliver(page, Buffer.alloc(4));
    const picture = page.locator('.lock-screen-picture');
    assert.equal(await page.evaluate(data => window.AppShareSignInPicture(data), lockScreenJpeg), true);
    await picture.tap();
    const synthetic = 'Synthetic input with more than sixteen characters';
    for (let i = 0; i < 3; i++) {
        assert.equal(await page.evaluate(data => window.AppShareSignInPicture(data), lockScreenJpeg), true);
    }
    await page.keyboard.insertText(synthetic);
    const messages = await page.evaluate(() => window.fixtureMessages.filter(m => m.type === 'inputBatch'));
    assert.equal(messages.length, 2);
    const click = Buffer.from(messages[0].data, 'base64');
    assert.equal(click.length, 12);
    assert.deepEqual([click[0], click[1], click[6], click[7]], [5, 1, 5, 0]);
    const keys = Buffer.from(messages[1].data, 'base64');
    assert.equal(keys.length, synthetic.length * 16);
    for (let i = 0; i < synthetic.length; i++) {
        const start = i * 16;
        assert.deepEqual([...keys.subarray(start, start + 4)], [4, 1, 0, 0]);
        assert.deepEqual([...keys.subarray(start + 8, start + 12)], [4, 0, 0, 0]);
        assert.equal(keys.readUInt32BE(start + 4), synthetic.charCodeAt(i));
        assert.equal(keys.readUInt32BE(start + 12), synthetic.charCodeAt(i));
    }
    assert.equal(await page.locator('.lock-screen-input').evaluate(el => el === document.activeElement), true);
    await page.keyboard.insertText('x'.repeat(129));
    assert.deepEqual(await page.evaluate(() => window.fixtureMessages.at(-1)), { type: 'error', code: 'bridgeOverload' });
    assert.equal(await page.evaluate(() => window.fixtureMessages.filter(m => m.type === 'inputBatch').length), 2);
});

test('shows the Lock Screen only after an explicit interactive authentication', async t => {
    const page = await openPage(t, true);
    const logs = await quietPage(page);
    const fixtureUsername = 'fixture-lock';
    const fixturePassword = 'fixture-pass';
    assert.equal(await page.evaluate(name => window.AppShareSignInAccount(name, true), fixtureUsername), true);
    await watchFormOpen(page);
    const session = await negotiate(page);
    assert.equal(await page.evaluate(() => window.usernameVisibleWhenFormShown), false);
    assert.equal(await page.evaluate(data => window.AppShareSignInPicture(data), lockScreenJpeg), false);
    assert.equal(await page.locator('#lock-screen').isVisible(), false);

    await page.locator('#password').fill(fixturePassword);
    await page.getByRole('button', { name: 'Sign in' }).click();
    const response = await nextMessage(page, 3);
    credentialProof(session, Buffer.from(response.data, 'base64'), fixtureUsername, fixturePassword);
    await ack(page);
    await deliver(page, Buffer.alloc(4));
    await page.locator('#lock-screen').waitFor({ state: 'visible' });
    assert.equal(await page.locator('.lock-screen-input').isHidden(), true);
    assert.equal(await page.evaluate(() => window.fixtureMessages.some(message => message.type === 'input')), false);
    assert.equal(await page.evaluate(data => window.AppShareSignInPicture(data), '!!!!'), false);
    assert.equal(await page.evaluate(data => window.AppShareSignInPicture(data), 'A'.repeat(349532)), false);
    assert.equal(await page.evaluate(data => window.AppShareSignInPicture(data), lockScreenJpeg), true);

    const picture = page.locator('.lock-screen-picture');
    await picture.waitFor({ state: 'visible' });
    const frame = await picture.evaluate(() => {
        const rules = [...document.styleSheets].flatMap(sheet => [...sheet.cssRules]);
        const value = selector => rules.find(rule => rule.selectorText === selector)?.style;
        const screen = value('.lock-screen');
        const image = value('.lock-screen-picture');
        return {
            position: screen.position,
            width: image.width,
            height: image.height,
            maxWidth: image.maxWidth,
            maxHeight: image.maxHeight,
            objectFit: image.objectFit,
        };
    });
    assert.equal(frame.position, 'fixed');
    assert.equal(frame.width, 'auto');
    assert.equal(frame.height, 'auto');
    assert.equal(frame.maxWidth, '100%');
    assert.equal(frame.maxHeight, '100%');
    assert.equal(frame.objectFit, '');

    await picture.tap();
    const input = page.locator('.lock-screen-input');
    assert.equal(await input.evaluate(node => node.type === 'password' && document.activeElement === node), true);
    await page.keyboard.insertText('a');
    await page.waitForFunction(() => window.fixtureMessages.some(message => message.type === 'input'));
    const packets = await page.evaluate(() => window.fixtureMessages.filter(message => message.type === 'input'));
    const decoded = packets.map(packet => [...Buffer.from(packet.data, 'base64')]);
    const coordinates = decoded[0].slice(2);
    assert.equal(coordinates.length, 4);
    assert.deepEqual(decoded, [
        [5, 1, ...coordinates], [5, 0, ...coordinates],
        [4, 1, 0, 0, 0, 0, 0, 97], [4, 0, 0, 0, 0, 0, 0, 97],
    ]);
    const posted = JSON.stringify(packets);
    assert.equal(posted.includes(fixtureUsername), false);
    assert.equal(posted.includes(fixturePassword), false);
    assert.equal(logs.some(line => line.includes(fixtureUsername) || line.includes(fixturePassword)), false);

    await page.getByRole('button', { name: 'Close' }).click();
    assert.equal(await page.locator('#lock-screen').isVisible(), false);
    assert.equal(await page.locator('#password').inputValue(), '');
    assert.equal(await page.locator('#account').textContent(), '');
    assert.equal(await page.evaluate(data => window.AppShareSignInPicture(data), lockScreenJpeg), false);
    assert.equal(await page.evaluate(() => window.fixtureMessages.at(-1).type), 'close');
});

test('clears a password when the sign-in page is backgrounded', async t => {
    const page = await openPage(t, true);
    const fixturePassword = 'fixture-pass';
    assert.equal(await page.evaluate(name => window.AppShareSignInAccount(name, true), 'fixture-lock'), true);
    await negotiate(page);
    await page.locator('#password').fill(fixturePassword);
    const hidden = await page.evaluate(() => {
        const prototype = Document.prototype;
        const descriptor = Object.getOwnPropertyDescriptor(prototype, 'hidden');
        if (!descriptor || !descriptor.configurable) {
            return false;
        }
        Object.defineProperty(prototype, 'hidden', { configurable: true, get: () => true });
        document.dispatchEvent(new Event('visibilitychange'));
        Object.defineProperty(prototype, 'hidden', descriptor);
        return true;
    });
    assert.equal(hidden, true);
    assert.equal(await page.locator('#password').inputValue(), '');
    assert.equal(await page.locator('#account').textContent(), '');
    assert.equal(await page.locator('#lock-screen').isVisible(), false);
    assert.equal(await page.evaluate(() => window.fixtureMessages.at(-1).type), 'close');
    assert.equal(JSON.stringify(await page.evaluate(() => window.fixtureMessages)).includes(fixturePassword), false);
});

test('rejects a late account and keeps the manual form for an empty ready', async t => {
    const page = await openPage(t, false);
    await watchFormOpen(page);
    await negotiate(page);
    assert.equal(await page.evaluate(() => window.usernameVisibleWhenFormShown), true);
    assert.equal(await page.locator('#username-field').isVisible(), true);
    assert.equal(await page.locator('#account-display').isVisible(), false);
    assert.equal(await page.evaluate(name => window.AppShareSignInAccount(name), 'fixture-user'), false);
    assert.equal(await page.locator('#username').isEditable(), true);
    await page.locator('#username').fill('fixture-user');
    await page.getByLabel('Mac password').fill('fixture-pass');
    await page.getByRole('button', { name: 'Cancel' }).click();
    assert.equal(await page.locator('#username').inputValue(), '');
    assert.equal(await page.locator('#password').inputValue(), '');
    assert.equal(await page.locator('#account').textContent(), '');
    assert.equal(await page.evaluate(() => window.fixtureMessages.at(-1).type), 'close');
});

test('renders a markup-like account as text and clears it on cancel', async t => {
    const page = await openPage(t, true);
    const logs = await quietPage(page);
    const fixtureUsername = '<img src=x onerror=window.injected=1>';
    assert.equal(Buffer.byteLength(fixtureUsername) <= 63, true);
    assert.equal(await page.evaluate(name => window.AppShareSignInAccount(name), fixtureUsername), true);
    await watchFormOpen(page);
    await negotiate(page);
    assert.equal(await page.evaluate(() => window.usernameVisibleWhenFormShown), false);
    const rendered = await page.evaluate(() => ({
        text: document.getElementById('account').textContent,
        children: document.getElementById('account').childElementCount,
        image: document.querySelector('#account img'),
        injected: window.injected,
        htmlHasTag: document.getElementById('account').innerHTML.includes('<'),
    }));
    assert.equal(rendered.text === fixtureUsername, true);
    assert.equal(rendered.children, 0);
    assert.equal(rendered.image, null);
    assert.equal(rendered.injected, undefined);
    assert.equal(rendered.htmlHasTag, false);
    await page.locator('#password').fill('fixture-pass');
    await page.getByRole('button', { name: 'Cancel' }).click();
    assert.equal(await page.locator('#account').textContent(), '');
    assert.equal(await page.locator('#password').inputValue(), '');
    assert.equal(await page.locator('#credentials').isVisible(), false);
    assert.equal(logs.some(line => line.includes(fixtureUsername) || line.includes('fixture-pass')), false);
    assert.equal(await page.evaluate(name => window.AppShareSignInAccount(name), fixtureUsername), false);
});

test('refuses no-auth and legacy VNC password security on the Android origin', async t => {
    const page = await openPage(t, false);
    await deliver(page, Buffer.from('RFB 003.008\n'));
    assert.equal((await nextMessage(page, 1)).type, 'send');
    await ack(page);
    await deliver(page, Buffer.from([2, 1, 2]));
    assert.deepEqual(await nextMessage(page, 2), { type: 'error', code: 'unsupportedSecurity' });
    assert.equal(await page.locator('#credentials').isVisible(), false);
    assert.equal(await page.evaluate(() => window.fixtureMessages.length), 3);
});
