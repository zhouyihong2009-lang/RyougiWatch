import assert from "node:assert/strict";
import { createServer } from "node:http";
import { link, mkdtemp, realpath, rm, symlink, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";
import { sendWatchFile } from "./send.js";

test("sends arbitrary bytes and rejects paths and links", async t => {
    const root = await mkdtemp(join(await realpath(tmpdir()), "ryougi-plugin-"));
    t.after(() => rm(root, { recursive: true, force: true }));
    const rows = [];
    const server = createServer(async (request, response) => {
        const parts = [];
        for await (const part of request) parts.push(part);
        rows.push([request.url, request.headers, Buffer.concat(parts)]);
        response.writeHead(201).end();
    });
    await new Promise(resolve => server.listen(0, "127.0.0.1", resolve));
    t.after(() => new Promise(resolve => server.close(resolve)));
    const deliveryId = "a".repeat(32);
    const env = {
        RYOUGI_WATCH_AGENT_OUTPUT_DIR: root,
        RYOUGI_WATCH_BRIDGE_PORT: String(server.address().port),
        BRIDGE_AGENT_UPLOAD_TOKEN: "b".repeat(40),
    };
    const name = "声音.mp3";
    const data = Buffer.from([0x49, 0x44, 0x33, 0x00, 0xff]);
    await writeFile(join(root, name), data);
    await sendWatchFile({ deliveryId, filename: name }, env);
    assert.equal(rows[0][0], "/v1/agent/files/" + deliveryId);
    assert.equal(Buffer.from(rows[0][1]["x-filename-b64"], "base64").toString(), name);
    assert.deepEqual(rows[0][2], data);
    await assert.rejects(sendWatchFile({ deliveryId, filename: "../secret" }, env));
    await symlink(join(root, name), join(root, "symlink.exe"));
    await assert.rejects(sendWatchFile({ deliveryId, filename: "symlink.exe" }, env));
    await link(join(root, name), join(root, "hardlink.exe"));
    await assert.rejects(sendWatchFile({ deliveryId, filename: "hardlink.exe" }, env));
    assert.equal(rows.length, 1);
});
