import { randomUUID } from "node:crypto";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { createRequire } from "node:module";
import { pathToFileURL } from "node:url";

const framePrefix = "RYOUGI_STREAM ";
const maxReplyBytes = 256 * 1024;
const maxPreviewChars = 512;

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

function assistantReasoning(message, showThinking) {
    if (message?.role !== "assistant" || !Array.isArray(message.content)) return null;
    let seen = false;
    let preview = "";
    for (const block of message.content) {
        if (block?.type === "reasoning_summary" && typeof block.text === "string" && block.text.trim()) {
            seen = true;
            if (!showThinking) continue;
            for (const character of block.text) {
                if (preview.length + character.length > maxPreviewChars) break;
                preview += character;
            }
        } else if (["thinking", "reasoning"].includes(block?.type)) {
            // The block type signals reasoning. Its private text never leaves this process.
            seen = true;
        }
    }
    return seen ? { preview } : null;
}

async function streamReply(input, GatewayClient) {
    const runId = randomUUID();
    let client;
    let sent = false;
    let acknowledged = false;
    let lastPreview;
    // The Gateway can send events before its RPC acknowledgment. Keep only the
    // latest event of each kind and emit them after recording delivery.
    const pending = new Map();
    try {
        return await new Promise((resolve, reject) => {
            const fail = kind => reject(Object.assign(new Error("OpenClaw Gateway chat failed"), { kind }));
            const forward = (type, text) => {
                if (!acknowledged) {
                    pending.set(type, text);
                } else if (type === "final") {
                    resolve(text);
                } else {
                    publish(type, text);
                }
            };
            client = new GatewayClient({
                url: "ws://127.0.0.1:" + input.port,
                token: input.token,
                clientName: "gateway-client",
                clientDisplayName: "Ryougi Watch Bridge",
                mode: "backend",
                scopes: ["operator.read", "operator.write"],
                sharedStateMode: "read-only",
                onClose: () => fail(),
                onConnectError: () => fail(),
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
                            ...(input.attachments ? { attachments: input.attachments } : {}),
                        });
                        acknowledged = true;
                        publish("delivered", null);
                        for (const [type, text] of pending) forward(type, text);
                        pending.clear();
                    } catch (error) {
                        fail(error?.code === "TIMEOUT" ? "timeout" : undefined);
                    }
                },
                onEvent: event => {
                    const payload = event.payload;
                    if (event.event !== "chat" || payload?.runId !== runId ||
                        payload.sessionKey !== input.sessionKey) return;
                    if (payload.state === "error" || payload.state === "aborted") {
                        const code = payload.errorCode ?? payload.error?.code;
                        fail(["TIMEOUT", "DEADLINE_EXCEEDED"].includes(code) ? "timeout" : undefined);
                        return;
                    }
                    if (payload.state !== "delta" && payload.state !== "final") return;
                    const reasoning = assistantReasoning(payload.message, input.showThinking);
                    if (reasoning && reasoning.preview !== lastPreview) {
                        lastPreview = reasoning.preview;
                        forward("thinking", reasoning.preview || null);
                    }
                    const text = assistantText(payload.message);
                    if (text && Buffer.byteLength(text) > maxReplyBytes) {
                        fail("invalid");
                        return;
                    }
                    if (payload.state === "delta" && text) forward("partial", text);
                    if (payload.state === "final") {
                        if (text?.trim()) forward("final", text);
                        else fail("invalid");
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
    const openClawRequire = createRequire(join(input.sdkRoot, "package.json"));
    const sdk = openClawRequire.resolve("openclaw/plugin-sdk/gateway-runtime");
    const { GatewayClient } = await import(pathToFileURL(sdk).href);
    publish("final", await streamReply(input, GatewayClient));
} catch (error) {
    if (error?.kind === "invalid" || error?.kind === "timeout") publish(error.kind, null);
    process.exitCode = 1;
}

