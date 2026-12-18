import { definePluginEntry } from "openclaw/plugin-sdk/plugin-entry";
import { sendWatchFile, WatchDeliveryError } from "./send.js";

const toolName = "ryougi_watch_send_file";

export default definePluginEntry({
    id: "ryougi-watch-files",
    name: "RyougiWatch file delivery",
    description: "Delivers a prepared file from the dedicated output directory.",
    register(api) {
        api.registerTool(context => {
            const agent = context.agentId;
            const chatAgent = process.env.RYOUGI_WATCH_AGENT_ID;
            const actionAgent = process.env.RYOUGI_WATCH_ACTION_AGENT_ID;
            const allowed = agent === actionAgent || (agent === chatAgent && agent?.toLowerCase() !== "main");
            if (!agent || !allowed ||
                !context.sessionKey?.startsWith("agent:" + agent + ":watch-")) return null;
            return {
                name: toolName,
                label: "Send Watch attachment",
                description: "Attach an existing file from the designated Watch output directory to the current Watch reply. Use the current Watch file delivery ID and the exact filename, not a path. This cannot generate files.",
                parameters: {
                    type: "object",
                    additionalProperties: false,
                    required: ["deliveryId", "filename"],
                    properties: {
                        deliveryId: { type: "string", pattern: "^[0-9a-f]{32}$" },
                        filename: { type: "string", minLength: 1, maxLength: 240 },
                    },
                },
                async execute(_id, params) {
                    try {
                        await sendWatchFile(params);
                        return { content: [{ type: "text", text: "File attached to the current Watch reply." }] };
                    } catch (error) {
                        const message = error instanceof WatchDeliveryError
                            ? error.message : "Unable to attach this file. Check the dedicated output directory and Bridge settings.";
                        return { content: [{ type: "text", text: message }], isError: true };
                    }
                },
            };
        }, { name: toolName, optional: true });
    },
});
