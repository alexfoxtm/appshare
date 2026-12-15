const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');
const { chromium } = require(process.env.APP_SHARE_PLAYWRIGHT || 'playwright');

async function openView(t) {
    const browser = await chromium.launch({
        executablePath: process.env.APP_SHARE_CHROME || undefined,
        args: ['--host-resolver-rules=MAP * ~NOTFOUND'],
    });
    t.after(() => browser.close());
    const page = await browser.newPage({ viewport: { width: 390, height: 740 }, hasTouch: true });
    await page.setContent(`<style>
        .lock-screen-stage { display: grid; place-items: center; width: 380px; height: 400px; }
    </style><div id="fixture" hidden></div>`);
    await page.addScriptTag({
        type: 'module',
        content: readFileSync(path.join(__dirname, 'lock-screen.js'), 'utf8') + `
            window.fixture = { sent: [], closed: false, visibleDuringClick: [] };
            fixture.view = new LockScreenView({
                container: document.getElementById('fixture'),
                send: packets => packets.forEach(bytes => {
                    fixture.sent.push([...bytes]);
                    if (bytes[0] === 5) fixture.visibleDuringClick.push(!fixture.view.input.hidden);
                }),
                close: () => { fixture.closed = true; },
            });
            fixture.jpeg = width => {
                const canvas = document.createElement('canvas');
                canvas.width = width;
                canvas.height = 180;
                const context = canvas.getContext('2d');
                context.fillStyle = '#3090b0';
                context.fillRect(0, 0, width, 180);
                return canvas.toDataURL('image/jpeg').split(',')[1];
            };
        `,
    });
    await page.waitForFunction(() => !!window.fixture?.view);
    return page;
}

function keyPackets(key) {
    const packet = Buffer.alloc(8);
    packet[0] = 4;
    packet[1] = 1;
    packet.writeUInt32BE(key, 4);
    const down = [...packet];
    packet[1] = 0;
    return [down, [...packet]];
}

test('forwards only intentional pointer and keyboard actions on the Lock Screen', async t => {
    const page = await openView(t);
    assert.equal(await page.evaluate(() => fixture.view.picture(fixture.jpeg(320))), false);
    await page.evaluate(() => fixture.view.show());
    assert.equal(await page.getByRole('button', { name: 'Keyboard' }).isDisabled(), true);
    assert.equal(await page.getByRole('button', { name: 'Return' }).isDisabled(), true);
    await page.getByRole('status').tap();
    await page.keyboard.type('waiting');
    assert.deepEqual(await page.evaluate(() => fixture.sent), []);
    assert.equal(await page.evaluate(() => fixture.view.picture(fixture.jpeg(320))), true);
    const image = page.getByRole('img', { name: 'Mac Lock Screen' });
    await image.waitFor();
    const box = await image.boundingBox();
    await page.touchscreen.tap(box.x - 4, box.y + 90);
    await page.mouse.move(box.x + 80, box.y + 90);
    await page.mouse.down();
    await page.mouse.move(box.x + 110, box.y + 90);
    await page.mouse.move(box.x + 80, box.y + 90);
    await page.mouse.up();
    const input = page.getByLabel('Type on the Mac Lock Screen');
    assert.equal(await input.isHidden(), true);
    assert.deepEqual(await page.evaluate(() => fixture.sent), []);
    await page.touchscreen.tap(box.x + 80, box.y + 90);
    assert.equal(await input.evaluate(node => document.activeElement === node), true);
    assert.deepEqual(await page.evaluate(() => fixture.visibleDuringClick), [false, false]);
    const keyboard = page.getByRole('button', { name: 'Keyboard' });
    await keyboard.evaluate(button => {
        // Exercise WebView behavior when the button does not take focus from the edit field.
        button.addEventListener('mousedown', event => event.preventDefault());
        fixture.view.input.addEventListener('focus', () => { fixture.reopened = true; });
    });
    await keyboard.click();
    assert.equal(await page.evaluate(() => fixture.reopened), true);
    // Programmatic DOM input, paste and button clicks must never generate remote input.
    await input.evaluate(node => {
        const marker = node.value;
        node.value = 'synthetic-ignored';
        node.dispatchEvent(new InputEvent('input', { inputType: 'insertText', data: 'synthetic-ignored' }));
        node.value = marker;
        document.querySelectorAll('.lock-screen-actions button')[1].click();
    });
    await page.keyboard.type('Az');
    const devtools = await page.context().newCDPSession(page);
    await devtools.send('Input.insertText', { text: 'ß世🙂' });
    await devtools.send('Input.imeSetComposition', { text: 'k', selectionStart: 1, selectionEnd: 1 });
    await devtools.send('Input.imeSetComposition', { text: 'かな', selectionStart: 2, selectionEnd: 2 });
    await input.evaluate(node => node.dispatchEvent(new CompositionEvent('compositionend', { data: 'synthetic' })));
    await devtools.send('Input.insertText', { text: 'かな' });
    // Cancelled composition should neither enter the preedit text nor block later keys.
    await devtools.send('Input.imeSetComposition', { text: 'discard', selectionStart: 7, selectionEnd: 7 });
    await devtools.send('Input.imeSetComposition', { text: '', selectionStart: 0, selectionEnd: 0 });
    await devtools.send('Input.dispatchKeyEvent', { type: 'rawKeyDown', key: 'Process',
        windowsVirtualKeyCode: 229, commands: ['DeleteBackward'] });
    assert.equal(await input.inputValue(), '\ufeff');
    await page.keyboard.press('Backspace');
    await page.keyboard.press('NumpadEnter');
    await page.getByRole('button', { name: 'Return' }).tap();
    assert.equal(await input.inputValue(), '');
    assert.deepEqual(await page.evaluate(() => fixture.sent), [
        [5, 1, 64, 0, 128, 0], [5, 0, 64, 0, 128, 0],
        ...keyPackets(0x41), ...keyPackets(0x7a), ...keyPackets(0xdf),
        ...keyPackets(0x01004e16), ...keyPackets(0x0101f642),
        ...keyPackets(0x0100304b), ...keyPackets(0x0100306a),
        ...keyPackets(0xff08), ...keyPackets(0xff08), ...keyPackets(0xff0d), ...keyPackets(0xff0d),
    ]);
    await page.getByRole('button', { name: 'Close' }).tap();
    assert.deepEqual(await page.evaluate(() => ({
        closed: fixture.closed,
        hidden: document.getElementById('fixture').hidden,
        children: document.getElementById('fixture').childElementCount,
        accepted: fixture.view.picture(fixture.jpeg(320)),
    })), { closed: true, hidden: true, children: 0, accepted: false });
});

test('rejects malformed and oversized frames, coalesces decodes and drops results after close', async t => {
    const page = await openView(t);
    const accepted = await page.evaluate(() => {
        fixture.view.show();
        const decode = HTMLImageElement.prototype.decode;
        fixture.decodes = [];
        HTMLImageElement.prototype.decode = function () {
            return new Promise((resolve, reject) => {
                fixture.decodes.push(() => decode.call(this).then(resolve, reject));
            });
        };
        const overLimit = btoa('\0'.repeat(256 * 1024 + 1));
        return ['AAAA', 'invalid!', overLimit, fixture.jpeg(4097), ...[320, 321, 322].map(fixture.jpeg)]
            .map(encoded => fixture.view.picture(encoded));
    });
    assert.deepEqual(accepted, [false, false, false, false, true, true, true]);
    assert.equal(await page.evaluate(() => fixture.decodes.length), 1);
    await page.evaluate(() => fixture.decodes[0]());
    await page.waitForFunction(() => fixture.decodes.length === 2);
    assert.equal(await page.locator('.lock-screen-picture').evaluate(image => image.naturalWidth), 320);
    await page.evaluate(() => fixture.decodes[1]());
    await page.waitForFunction(() => document.querySelector('.lock-screen-picture')?.naturalWidth === 322);
    await page.evaluate(() => fixture.view.picture(fixture.jpeg(323)));
    await page.waitForFunction(() => fixture.decodes.length === 3);
    await page.getByRole('button', { name: 'Close' }).tap();
    await page.evaluate(async () => {
        await fixture.decodes[2]().catch(() => {});
        await new Promise(requestAnimationFrame);
    });
    assert.equal(await page.locator('.lock-screen-picture').count(), 0);
    assert.deepEqual(await page.evaluate(() => fixture.sent), []);
});
