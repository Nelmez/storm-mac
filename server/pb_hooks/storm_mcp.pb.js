/// <reference path="../pb_data/types.d.ts" />
//
// Storm MCP endpoint: lets Claude read and manage Storm tasks and events.
//
//   POST /mcp   MCP "Streamable HTTP" (JSON responses, no sessions)
//
// Auth: every request must send `Authorization: Bearer <token>`, where <token> is the
// "token" in ../storm_mcp.json (next to the pocketbase binary). Without that file the
// endpoint stays switched off. PocketBase reloads this file by itself when it changes.

routerAdd("POST", "/mcp", (e) => {
  const lib = require(`${__hooks}/storm_mcp_lib.js`);
  return lib.handle(e);
});

routerAdd("GET", "/mcp", (e) => {
  return e.json(405, { error: "Use POST for MCP requests." });
});

routerAdd("DELETE", "/mcp", (e) => {
  return e.json(405, { error: "This server keeps no sessions." });
});
