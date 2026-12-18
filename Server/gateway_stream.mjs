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

const extensionId = /^[A-Za-z0-9._:-]{1,128}$/;

function activity(payload, index) {
    const data = payload.data ?? {};
    if (payload.stream === "tool" && ["start", "result", "error"].includes(data.phase)) {
        const title = data.name ?? data.toolName;
        if (typeof title !== "string") return;
        const args = data.args ?? data.arguments ?? {};
        const detail = ["command", "file_path", "filePath", "path", "query"]
            .map(key => args[key]).find(value => typeof value === "string");
        return { id: String(index), kind: "tool", title: title.slice(0, 120),
            phase: data.phase === "result" && (data.isError === true || data.toolErrorSummary) ? "error" : data.phase,
            ...(detail ? { detail: detail.slice(0, 512) } : {}) };
    }
    if (payload.stream === "plan" && Array.isArray(data.steps)) {
        const detail = data.steps.slice(0, 8).map(step => {
            const text = step?.step ?? step?.text ?? step?.title;
            return typeof text === "string" ? text : "";
        }).filter(Boolean).join("\n");
        if (detail) return { id: String(index), kind: "plan", title: "计划", detail: detail.slice(0, 512) };
    }
}

async function gatewayInfo(input, GatewayClient) {
    let client;
    try {
        return await new Promise((resolve, reject) => {
            client = new GatewayClient({
                url: "ws://127.0.0.1:" + input.port,
                token: input.token,
                clientName: "gateway-client",
                clientDisplayName: "RyougiCodex",
                mode: "backend",
                scopes: ["operator.read"],
                sharedStateMode: "read-only",
                onClose: () => reject(new Error("Gateway closed")),
                onConnectError: reject,
                onHelloOk: async () => {
                    if (input.operation === "thinkingLevels") {
                        try {
                            const result = await client.request("sessions.list", { limit: 1 });
                            const defaults = result.defaults ?? {};
                            resolve(defaults.thinkingLevels?.map(level => level.id) ?? defaults.thinkingOptions ?? []);
                        } catch (error) {
                            reject(error);
                        }
                        return;
                    }
                    const [skills, plugins] = await Promise.allSettled([
                        client.request("skills.status", { agentId: input.agentId }),
                        client.request("plugins.list", {}),
                    ]);
                    const fallback = plugins.status === "rejected"
                        ? await client.request("tools.catalog", { agentId: input.agentId }).catch(() => null)
                        : null;
                    if (skills.status === "rejected" && plugins.status === "rejected" && !fallback) {
                        reject(new Error("Gateway extension discovery failed"));
                        return;
                    }
                    const byId = new Map();
                    const add = (id, name, kind, available) => {
                        if (typeof id !== "string" || !extensionId.test(id)) return;
                        byId.set(kind + ":" + id, { id, name: typeof name === "string" ? name.slice(0, 120) : id,
                            kind, available });
                    };
                    for (const entry of (skills.value?.skills ?? [])) {
                        add(entry.skillKey ?? entry.name, entry.name, "skill",
                            entry.eligible === true && entry.disabled !== true && entry.blockedByAllowlist !== true);
                    }
                    for (const entry of (plugins.value?.plugins ?? [])) {
                        if (entry.installed === false) continue;
                        add(entry.id, entry.name, "plugin", entry.runtime?.state === "active" || (entry.runtime == null &&
                            (entry.enabled === true || entry.status === "loaded")));
                    }
                    for (const group of (fallback?.groups ?? [])) {
                        if (group.source === "plugin" || group.id?.startsWith("plugin:")) {
                            const id = group.pluginId ?? group.id?.slice(7);
                            if (!byId.has("plugin:" + id)) add(id, group.label, "plugin", true);
                        }
                    }
                    resolve({ rows: [...byId.values()],
                        pluginsComplete: plugins.status === "fulfilled", skillsComplete: skills.status === "fulfilled" });
                },
            });
            client.start();
        });
    } finally {
        await client?.stopAndWait();
    }
}

async function streamReply(input, GatewayClient) {
    const runId = randomUUID();
    let client;
    let sent = false;
    let acknowledged = false;
    let lastPreview;
    let activityIndex = 0;
    // The Gateway can send events before its RPC acknowledgment. Keep only the
    // latest event of each kind and emit them after recording delivery.
    const pending = new Map();
    try {
        return await new Promise((resolve, reject) => {
            const fail = kind => reject(Object.assign(new Error("OpenClaw Gateway chat failed"), { kind }));
            const forward = (type, text) => {
                if (!acknowledged) {
                    if (type === "activity") pending.set("activity:" + text.id, text);
                    else pending.set(type, text);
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
                ...(input.agentMode ? { caps: ["tool-events"] } : {}),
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
                        for (const [type, text] of pending) forward(type.split(":")[0], text);
                        pending.clear();
                    } catch (error) {
                        fail(error?.code === "TIMEOUT" ? "timeout" : undefined);
                    }
                },
                onEvent: event => {
                    const payload = event.payload;
                    if (input.agentMode && event.event === "agent" && payload?.runId === runId &&
                        (!payload.sessionKey || payload.sessionKey === input.sessionKey) && activityIndex < 100) {
                        const item = activity(payload, activityIndex);
                        if (item) {
                            activityIndex += 1;
                            forward("activity", item);
                        }
                        return;
                    }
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
                        if (text?.trim() || input.allowEmptyFinal) forward("final", text ?? "");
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
    if (["extensions", "thinkingLevels"].includes(input.operation)) {
        publish(input.operation, await gatewayInfo(input, GatewayClient));
    }
    else publish("final", await streamReply(input, GatewayClient));
} catch (error) {
    if (error?.kind === "invalid" || error?.kind === "timeout") publish(error.kind, null);
    process.exitCode = 1;
}

