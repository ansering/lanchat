import { execFileSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { copyFileSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

// Windows x64 SDK 1.1.3 only. The offsets refer to this exact official DLL.
const root = fileURLToPath(new URL('../', import.meta.url));
const sdk = resolve(process.argv[2] ?? process.env.CANGJIE_HOME ??
    join(root, 'target/windows-sdk-1.1.3/cangjie'));
const platform = 'windows_x86_64_cjnative';
const runtime = join(sdk, 'runtime', 'lib', platform);
const stdx = join(root, 'local-libs', platform, 'dynamic', 'stdx');
const output = join(root, 'target', 'windows-local');
const runtimeName = 'libcangjie-runtime.dll';
const original = readFileSync(join(runtime, runtimeName));
const hash = createHash('sha256').update(original).digest('hex');
if (hash !== 'ca65f2b82121a0587e03203314fc723724058d59d42391aa1e19b3eb69463b27') {
    throw new Error('This build requires the original Windows x64 SDK 1.1.3 runtime DLL.');
}

// ReadWinModuleAtInit must keep the list head as the end marker and step
// to its first entry before reading a module name (cangjie_runtime issue #2).
original[0x1c208] = 0x8d;
original[0x1c22b] = 0x04;
const toolRuntime = join(output, 'tool-runtime');
mkdirSync(toolRuntime, { recursive: true });
writeFileSync(join(toolRuntime, runtimeName), original);

const env = { ...process.env, CANGJIE_HOME: sdk };
const pathKey = Object.keys(env).find(key => key.toUpperCase() === 'PATH') ?? 'Path';
env[pathKey] = [toolRuntime, runtime, join(sdk, 'bin'), join(sdk, 'tools/bin'),
    join(sdk, 'tools/lib'), join(sdk, 'lib', platform), stdx, env[pathKey]].join(';');
const cjpm = join(sdk, 'tools/bin/cjpm.exe');
const options = { cwd: root, env, stdio: 'inherit' };
// The Windows CRT must supply UTF-8 argv for Cangjie account commands.
execFileSync('windres', ['-J', 'rc', '-O', 'coff', '-o', join(output, 'utf8-manifest.o')],
    { cwd: root, input: '1 24 "scripts/windows-utf8.manifest"\n' });
execFileSync(cjpm, ['check'], options);
execFileSync(cjpm, ['build', '--target-dir', output], options);

const bin = join(output, 'release/bin');
copyFileSync(join(toolRuntime, runtimeName), join(bin, runtimeName));
for (const name of ['libboundscheck', 'libcangjie-std-core', 'libcangjie-std-collection',
    'libcangjie-std-convert', 'libcangjie-std-math']) {
    copyFileSync(join(runtime, name + '.dll'), join(bin, name + '.dll'));
}
for (const name of ['libstdx.encoding.json', 'libstdx.encoding.base64', 'libstdx.serialization.serialization']) {
    copyFileSync(join(stdx, name + '.dll'), join(bin, name + '.dll'));
}
const cargoEnv = { ...process.env, RUSTUP_TOOLCHAIN: process.env.RUSTUP_TOOLCHAIN ?? '1.96-x86_64-pc-windows-gnu',
    CARGO_TARGET_DIR: join(root, 'ui/target') };
execFileSync('cargo', ['build', '--release', '--manifest-path', 'ui/Cargo.toml'],
    { cwd: root, env: cargoEnv, stdio: 'inherit' });
const standaloneClient = join(output, 'lanchat-client.exe');
copyFileSync(join(cargoEnv.CARGO_TARGET_DIR, 'release/lanchat-ui.exe'), join(bin, 'lanchat-ui.exe'));
copyFileSync(join(cargoEnv.CARGO_TARGET_DIR, 'release/lanchat-ui.exe'), standaloneClient);
console.log(`Windows release: ${bin}`);
console.log(`Standalone client: ${standaloneClient}`);
