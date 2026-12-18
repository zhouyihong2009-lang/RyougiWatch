import { constants } from "node:fs";
import { lstat, open, realpath } from "node:fs/promises";
import { isAbsolute, join, resolve } from "node:path";

const maxBytes = 10 * 1024 * 1024;
export class WatchDeliveryError extends Error {}

export async function sendWatchFile({ deliveryId, filename }, env = process.env) {
    if (typeof deliveryId !== "string" || !/^[0-9a-f]{32}$/.test(deliveryId) ||
        typeof filename !== "string" || filename !== filename.trim() ||
        !filename || filename === "." || filename === ".." || /[/\\\p{Cc}\p{Cf}\p{Cs}]/u.test(filename) ||
        Buffer.byteLength(filename) > 240) {
        throw new WatchDeliveryError("Use the current delivery ID and a plain filename.");
    }
    const root = env.RYOUGI_WATCH_AGENT_OUTPUT_DIR;
    const port = Number(env.RYOUGI_WATCH_BRIDGE_PORT || 8787);
    const token = env.BRIDGE_AGENT_UPLOAD_TOKEN;
    if (!root || !isAbsolute(root) || !Number.isInteger(port) || port < 1 || port > 65535 ||
        !/^[!-~]{32,}$/.test(token || "") || !constants.O_NOFOLLOW || !process.getuid) {
        throw new WatchDeliveryError("Watch file delivery is not configured.");
    }
    const directory = await realpath(root);
    const rootInfo = await lstat(directory);
    if (resolve(root) !== directory || directory === "/" || !rootInfo.isDirectory() || rootInfo.uid !== process.getuid() ||
        (rootInfo.mode & 0o077) !== 0) {
        throw new WatchDeliveryError("The Watch output directory must be private and owned by the Agent service.");
    }
    const file = await open(join(directory, filename), constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK);
    let content;
    try {
        const stat = await file.stat();
        if (!stat.isFile() || stat.nlink !== 1 || stat.uid !== process.getuid()) {
            throw new WatchDeliveryError("Only regular files without hard links in the Watch output directory can be sent.");
        }
        if (stat.size > maxBytes) throw new WatchDeliveryError("The file exceeds 10 MiB.");
        content = Buffer.alloc(stat.size);
        let offset = 0;
        while (offset < content.length) {
            const { bytesRead } = await file.read(content, offset, content.length - offset, offset);
            if (!bytesRead) throw new WatchDeliveryError("File changed while reading.");
            offset += bytesRead;
        }
        const after = await file.stat();
        if (after.size !== stat.size || after.mtimeMs !== stat.mtimeMs) {
            throw new WatchDeliveryError("File changed while reading.");
        }
    } finally {
        await file.close();
    }
    const result = await fetch("http://127.0.0.1:" + port + "/v1/agent/files/" + deliveryId, {
        method: "POST",
        headers: {
            Authorization: "Bearer " + token,
            "X-Filename-B64": Buffer.from(filename).toString("base64"),
            "Content-Type": "application/octet-stream",
        },
        body: content,
        redirect: "error",
        signal: AbortSignal.timeout(20_000),
    });
    await result.body?.cancel();
    if (result.status !== 201) {
        throw new WatchDeliveryError("Bridge did not accept the Watch attachment (HTTP " + result.status + ").");
    }
}
