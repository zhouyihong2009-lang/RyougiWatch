import { randomUUID } from "node:crypto";
import { readFileSync, realpathSync } from "node:fs";
import { createRequire } from "node:module";
import { pathToFileURL } from "node:url";

const framePrefix = "RYOUGI_STREAM ";

function publish(type, text) {
    process.stdout.write(framePrefix + JSON.stringify({ type, text }) + "\n");
}

function assistantText(message) {
    if (message?.role !== "assistant") return undefined;
    if (typeof message.content === "string") return message.content;
    if (!Array.isArray(message.content)) return undefined;
    return message.content
        .filter(block => block?.type === "text" && typeof block.text === "string")
        .map(block => block.text)
        .join("");
}

async function streamReply(input, GatewayClient) {
    const runId = randomUUID();
    let client;
    let sent = false;
    try {
        return await new Promise((resolve, reject) => {
            const fail = () => reject(new Error("OpenClaw Gateway chat failed"));
            client = new GatewayClient({
                url: "ws://127.0.0.1:" + input.port,
                token: input.token,
                clientName: "gateway-client",
                clientDisplayName: "Ryougi Watch Bridge",
                mode: "backend",
                scopes: ["operator.read", "operator.write"],
                sharedStateMode: "read-only",
                onClose: fail,
                onConnectError: fail,
                onHelloOk: async () => {
                    if (sent) return;
                    sent = true;
                    try {
                        await client.request("chat.send", {
                            sessionKey: input.sessionKey,
                            message: input.message,
                            idempotencyKey: runId,
                            thinking: input.thinking,
                            deliver: false,
                            timeoutMs: input.timeoutMs,
                        });
                    } catch {
                        fail();
                    }
                },
                onEvent: event => {
                    const payload = event.payload;
                    if (event.event !== "chat" || payload?.runId !== runId ||
                        payload.sessionKey !== input.sessionKey) return;
                    if (payload.state === "error" || payload.state === "aborted") {
                        fail();
                        return;
                    }
                    const text = assistantText(payload.message);
                    if (payload.state === "delta" && text !== undefined) publish("partial", text);
                    if (payload.state === "final") {
                        if (text?.trim()) resolve(text);
                        else fail();
                    }
                },
            });
            client.start();
        });
    } finally {
        await client?.stopAndWait();
    }
}

try {
    const input = JSON.parse(readFileSync(0, "utf8"));
    const openClawRequire = createRequire(realpathSync(input.openClawExecutable));
    const sdk = openClawRequire.resolve("openclaw/plugin-sdk/gateway-runtime");
    const { GatewayClient } = await import(pathToFileURL(sdk).href);
    publish("final", await streamReply(input, GatewayClient));
} catch {
    process.exitCode = 1;
}

