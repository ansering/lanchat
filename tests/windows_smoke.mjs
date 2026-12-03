import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { once } from 'node:events';
import { copyFileSync, mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { createServer } from 'node:net';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createInterface } from 'node:readline';
import { setTimeout as delay } from 'node:timers/promises';
import { fileURLToPath } from 'node:url';

const bin = fileURLToPath(new URL('../target/windows-local/release/bin/', import.meta.url));
const standalone = fileURLToPath(new URL('../target/windows-local/lanchat-client.exe', import.meta.url));
const main = join(bin, 'main.exe');
const ui = join(bin, 'lanchat-ui.exe');
const cwd = mkdtempSync(join(tmpdir(), 'lanchat-smoke-'));
const env = Object.fromEntries(Object.entries(process.env).filter(([key]) =>
    !['path', 'cangjie_home'].includes(key.toLowerCase())));
env.Path = `${env.SystemRoot}\\System32;${env.SystemRoot}`;
const opts = { cwd, env, windowsHide: true };
const children = [];
const password = '仓颉课程设计🙂'.repeat(3);
const oldPassword = 'first-pass';

function cli(args, input) {
    const run = spawnSync(main, args, { ...opts, input, encoding: 'utf8', timeout: 10000 });
    assert.equal(run.status, 0, run.error?.message || run.stderr || run.stdout);
    return run.stdout;
}

function start(exe, args, options = {}) {
    const child = spawn(exe, args, { ...opts, ...options });
    children.push(child);
    child.stderr.on('data', data => process.stderr.write(data));
    return child;
}

async function until(description, test) {
    const end = Date.now() + 10000;
    do {
        const value = test();
        if (value) return value;
        await delay(20);
    } while (Date.now() < end);
    throw Error(`Timed out waiting for ${description}`);
}

function bridge(port) {
    const child = start(main, ['bridge']);
    const events = [];
    createInterface({ input: child.stdout, crlfDelay: Infinity })
        .on('line', line => events.push(JSON.parse(line)));
    let attempt = 0;
    const send = cmd => child.stdin.write(JSON.stringify(cmd) + '\n');
    return {
        child, events, send,
        login(username, pass = password) {
            attempt++;
            send({ cmd: 'login', host: '127.0.0.1', port, username, password: pass });
        },
        wait(kind, predicate = () => true, since = 0) {
            return until(`${child.pid} attempt ${attempt} ${kind}`, () => {
                assert.equal(child.exitCode, null, `bridge exited: ${child.exitCode}`);
                return events.slice(since).find(e => e.attempt === attempt && e.event === kind && predicate(e));
            });
        },
    };
}

async function run() {
    for (const name of ['alice', 'bob', 'charlie', 'disabled']) {
        cli(['account', 'add', name, name === 'alice' ? oldPassword : password]);
    }
    cli(['account', 'disable', 'bob']);
    assert.match(cli(['account', 'list']), /bob disabled/);
    cli(['account', 'enable', 'bob']);
    cli(['account', 'disable', 'disabled']);
    cli(['account', 'reset', 'alice'], password + '\n');
    assert.deepEqual(cli(['account', 'list']).trim().split(/\r?\n/),
        ['alice enabled', 'bob enabled', 'charlie enabled', 'disabled disabled']);
    const data = readFileSync(join(cwd, 'data/accounts.json'), 'utf8');
    assert(!data.includes(password) && !data.includes(oldPassword));
    const { accounts } = JSON.parse(data);
    assert.equal(new Set(accounts.map(a => a.salt)).size, 4);
    for (const a of accounts) {
        assert.equal(a.kdf, 'sha256-salted');
        assert.equal(a.verifier, createHash('sha256').update(Buffer.from(a.salt, 'base64'))
            .update(password).digest('base64'));
    }
    console.log('PASS account commands, UTF-8 prompt, salts and SHA-256 verifiers');

    const reservation = createServer().listen(0, '127.0.0.1');
    await once(reservation, 'listening');
    const { port } = reservation.address();
    await new Promise(done => reservation.close(done));
    const server = start(main, ['server', String(port), '127.0.0.1']);
    let output = '';
    server.stdout.on('data', chunk => { output += chunk; });
    await until('server listening', () => {
        assert.equal(server.exitCode, null, output);
        return output.includes(String(port));
    });

    const [alice, bob, charlie] = Array.from({ length: 3 }, () => bridge(port));
    alice.login('alice', oldPassword);
    await alice.wait('disconnected', e => e.message.includes('密码'));
    alice.login('disabled');
    await alice.wait('disconnected', e => e.message.includes('禁用'));
    for (const [name, client] of [['alice', alice], ['bob', bob], ['charlie', charlie]]) {
        client.login(name);
        await client.wait('login_ok', e => e.username === name);
    }
    const peers = [alice, bob, charlie];
    for (const c of peers) await c.wait('users', e => e.users.join(',') === 'alice,bob,charlie');
    console.log('PASS authentication, simultaneous clients and online lists');

    const room = '你好 🙂';
    const dm = '只给 Bob\n第二行 🙂';
    const message = (conversation, text, from = 'alice') =>
        e => e.conversation === conversation && e.text === text && e.from === from;
    alice.send({ cmd: 'send', conversation: '', text: room });
    for (const c of peers) await c.wait('message', message('', room));
    alice.send({ cmd: 'send', conversation: 'bob', text: dm });
    await alice.wait('message', message('bob', dm));
    await bob.wait('message', message('alice', dm));
    // The next room echo establishes that Charlie has read past the private delivery.
    alice.send({ cmd: 'send', conversation: '', text: '群聊继续' });
    await charlie.wait('message', message('', '群聊继续'));
    assert(!charlie.events.some(e => e.text === dm));
    alice.send({ cmd: 'send', conversation: '', text: 'invalid\u0000text' });
    await alice.wait('error', e => e.message.includes('控制字符'));
    console.log('PASS Unicode broadcast, private recipients, multiline body and control rejection');

    charlie.login('bob');
    await charlie.wait('login_ok', e => e.username === 'bob');
    await bob.wait('disconnected');
    await charlie.wait('users', e => e.users.join(',') === 'alice,bob');
    charlie.send({ cmd: 'send', conversation: '', text: '已重新登录' });
    await alice.wait('message', message('', '已重新登录', 'bob'));
    const after = alice.events.length;
    charlie.send({ cmd: 'disconnect' });
    await charlie.wait('disconnected');
    await alice.wait('users', e => e.users.join(',') === 'alice', after);
    alice.send({ cmd: 'send', conversation: 'bob', text: '在吗' });
    await alice.wait('error', e => e.message.includes('离线'), after);
    for (const c of [alice, bob]) c.send({ cmd: 'quit' });
    charlie.child.stdin.end();
    await until('quit and EOF exits', () => peers.every(c => c.child.exitCode !== null));
    assert(peers.every(c => c.child.exitCode === 0));
    console.log('PASS session replacement, disconnect, offline error and bridge shutdown');

    const ps = join(env.SystemRoot, 'System32/WindowsPowerShell/v1.0/powershell.exe');
    for (const useLauncher of [false, true]) {
        const args = ['127.0.0.1', String(port)];
        const app = useLauncher ? start(main, ['client', ...args]) : start(ui, args, { windowsHide: false });
        await delay(1500);
        if (!useLauncher) assert.equal(app.exitCode, null, 'GUI exited during startup');
        // Input methods can own the first window of a process. Close the named chat window.
        const close = spawnSync(ps, ['-NoProfile', '-NonInteractive', '-Command', `
            $ErrorActionPreference = 'Stop'
            Add-Type -AssemblyName UIAutomationClient,UIAutomationTypes
            $guiId = ${app.pid}
            ${useLauncher ? `$gui = Get-CimInstance Win32_Process -Filter "ParentProcessId=${app.pid} AND Name='lanchat-ui.exe'"
            if (!$gui -or $gui.CommandLine -notmatch '127\\.0\\.0\\.1.*${port}') { throw 'Launcher arguments missing' }
            $guiId = $gui.ProcessId` : ''}
            $guiProcess = Get-Process -Id $guiId
            $bridge = Get-CimInstance Win32_Process -Filter "ParentProcessId=$guiId AND Name='main.exe'"
            if (!$bridge) { throw 'Missing Cangjie bridge' }
            $bridgeProcess = Get-Process -Id $bridge.ProcessId
            $byProcess = New-Object Windows.Automation.PropertyCondition([Windows.Automation.AutomationElement]::ProcessIdProperty, [int]$guiId)
            $windows = [Windows.Automation.AutomationElement]::RootElement.FindAll([Windows.Automation.TreeScope]::Children, $byProcess)
            $chat = $windows | Where-Object { $_.Current.Name -eq 'LAN Chat' }
            if (!$chat) { throw 'Missing LAN Chat window' }
            $chat.GetCurrentPattern([Windows.Automation.WindowPattern]::Pattern).Close()
            if (!$guiProcess.WaitForExit(5000) -or !$bridgeProcess.WaitForExit(5000)) { throw 'GUI or bridge did not exit' }
        `], { ...opts, encoding: 'utf8', timeout: 15000 });
        assert.equal(close.status, 0, close.error?.message || close.stderr);
        await until('GUI or launcher shutdown', () => app.exitCode !== null);
        assert.equal(app.exitCode, 0);
    }
    console.log('PASS direct GUI and client launcher, arguments, window title and bridge teardown');

    const isolatedDir = mkdtempSync(join(tmpdir(), 'lanchat-standalone-'));
    try {
        const isolatedExe = join(isolatedDir, 'lanchat-client.exe');
        copyFileSync(standalone, isolatedExe);
        const solo = start(isolatedExe, ['127.0.0.1', String(port)], { cwd: isolatedDir, windowsHide: false });
        await delay(1500);
        assert.equal(solo.exitCode, null, 'Standalone single-exe client exited during startup');
        const closeSolo = spawnSync(ps, ['-NoProfile', '-NonInteractive', '-Command', `
            $ErrorActionPreference = 'Stop'
            Add-Type -AssemblyName UIAutomationClient,UIAutomationTypes
            $guiId = ${solo.pid}
            $guiProcess = Get-Process -Id $guiId
            $bridge = Get-CimInstance Win32_Process -Filter "ParentProcessId=$guiId AND Name='main.exe'"
            if (!$bridge) { throw 'Missing extracted Cangjie bridge' }
            $bridgeProcess = Get-Process -Id $bridge.ProcessId
            $byProcess = New-Object Windows.Automation.PropertyCondition([Windows.Automation.AutomationElement]::ProcessIdProperty, [int]$guiId)
            $windows = [Windows.Automation.AutomationElement]::RootElement.FindAll([Windows.Automation.TreeScope]::Children, $byProcess)
            $chat = $windows | Where-Object { $_.Current.Name -eq 'LAN Chat' }
            if (!$chat) { throw 'Missing LAN Chat window' }
            $chat.GetCurrentPattern([Windows.Automation.WindowPattern]::Pattern).Close()
            if (!$guiProcess.WaitForExit(5000) -or !$bridgeProcess.WaitForExit(5000)) { throw 'Standalone GUI or bridge did not exit' }
        `], { ...opts, cwd: isolatedDir, encoding: 'utf8', timeout: 15000 });
        assert.equal(closeSolo.status, 0, closeSolo.error?.message || closeSolo.stderr);
        await until('Standalone GUI shutdown', () => solo.exitCode !== null);
        assert.equal(solo.exitCode, 0);
        console.log('PASS standalone single-file lanchat-client.exe with zero side-by-side DLLs');
    } finally {
        rmSync(isolatedDir, { recursive: true, force: true });
    }
}

try {
    await run();
} finally {
    await Promise.all(children.map(async child => {
        if (child.exitCode === null && child.signalCode === null) {
            const stopped = once(child, 'exit');
            child.kill();
            await stopped;
        }
    }));
    rmSync(cwd, { recursive: true, force: true });
}
