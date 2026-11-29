// =============================================================================
// mac-ops MCP server (stdio, JSON-RPC 2.0, one message per line)
//
// Run by "mac-ops mcp" through /usr/bin/osascript -l JavaScript (JXA), which
// ships with every macOS, so no runtime dependency is added. zsh has no JSON
// parser, /usr/bin/jq only exists on recent macOS and /usr/bin/python3 may be
// a Command Line Tools stub.
//
// Protocol: the initialize handshake of MCP revision 2025-11-25 (and the
// earlier revisions below). A client that probes with server/discover gets
// "Method not found" and falls back to initialize, as the 2026-07-28 stdio
// binding specifies for servers of the initialize era.
//
// Read-only: each tool runs bin/mac-ops with a fixed argument list (no shell;
// the only client value passed on is a validated integer). run, purge,
// restore, install, uninstall and monitor are never exposed.
//
// Usage: osascript -l JavaScript server.js <path to bin/mac-ops> <version>
// =============================================================================

ObjC.import('Foundation');

var PROTOCOL_VERSIONS = ['2025-11-25', '2025-06-18', '2025-03-26', '2024-11-05'];
var MAX_OUTPUT_CHARS = 200000;

var READ_ONLY = {
  readOnlyHint: true,
  destructiveHint: false,
  idempotentHint: true,
  openWorldHint: false
};
var NO_ARGS = { type: 'object', properties: {}, additionalProperties: false };

// Tool name -> definition and the fixed mac-ops argument list it runs
var TOOLS = [
  {
    name: 'status',
    title: 'mac-ops status',
    description: 'Health of mac-ops: last run and its exit status, errors, warnings, data items moved, launchd agents, trash and disk usage. Output of "mac-ops status".',
    inputSchema: NO_ARGS,
    annotations: READ_ONLY,
    argv: function () { return ['status']; }
  },
  {
    name: 'config',
    title: 'mac-ops config',
    description: 'Effective mac-ops configuration: every setting with its value and source (env, file, default). Output of "mac-ops config" (creates the ~/.mac-ops directories if they are missing).',
    inputSchema: NO_ARGS,
    annotations: READ_ONLY,
    argv: function () { return ['config']; }
  },
  {
    name: 'runs',
    title: 'mac-ops runs',
    description: 'The last N cleanup runs (time, exit status, items, data items, errors, warnings). Output of "mac-ops runs N".',
    inputSchema: {
      type: 'object',
      properties: {
        count: { type: 'integer', minimum: 1, maximum: 1000, description: 'Number of runs to list (default 20)' }
      },
      additionalProperties: false
    },
    annotations: READ_ONLY,
    argv: function (args) {
      var n = args.count === undefined ? 20 : args.count;
      if (typeof n !== 'number' || !isFinite(n) || Math.floor(n) !== n || n < 1 || n > 1000) {
        throw new ToolInputError('count must be an integer from 1 to 1000');
      }
      return ['runs', String(n)];
    }
  },
  {
    name: 'list-trash',
    title: 'mac-ops list-trash',
    description: 'Items in the mac-ops trash with their original path, run and expiry. Output of "mac-ops list-trash".',
    inputSchema: NO_ARGS,
    annotations: READ_ONLY,
    argv: function () { return ['list-trash']; }
  },
  {
    name: 'run-dry-run',
    title: 'mac-ops run --dry-run',
    description: 'Preview what a cleanup run would move or signal, without moving, signalling or deleting anything. Output of "mac-ops run --dry-run". It appends to the mac-ops log and holds the run lock while it runs (a scheduled run at that moment is skipped). Can take a minute or more.',
    inputSchema: NO_ARGS,
    annotations: READ_ONLY,
    argv: function () { return ['run', '--dry-run']; }
  }
];

function ToolInputError(message) { this.message = message; }

var macOpsBin = '';
var serverVersion = 'unknown';
var initialized = false;

var stdoutHandle = $.NSFileHandle.fileHandleWithStandardOutput;
var stderrHandle = $.NSFileHandle.fileHandleWithStandardError;

function writeHandle(handle, text) {
  handle.writeData($(text).dataUsingEncoding($.NSUTF8StringEncoding));
}

function logErr(text) {
  writeHandle(stderrHandle, '[mac-ops mcp] ' + text + '\n');
}

function send(message) {
  // JSON.stringify escapes newlines inside strings: one message per line
  writeHandle(stdoutHandle, JSON.stringify(message) + '\n');
}

function reply(id, result) {
  send({ jsonrpc: '2.0', id: id, result: result });
}

function replyError(id, code, message, data) {
  var error = { code: code, message: message };
  if (data !== undefined) error.data = data;
  send({ jsonrpc: '2.0', id: id, error: error });
}

function findTool(name) {
  for (var i = 0; i < TOOLS.length; i++) {
    if (TOOLS[i].name === name) return TOOLS[i];
  }
  return null;
}

function toolList() {
  return TOOLS.map(function (t) {
    return {
      name: t.name,
      title: t.title,
      description: t.description,
      inputSchema: t.inputSchema,
      annotations: t.annotations
    };
  });
}

// Run bin/mac-ops with a fixed argument list. No shell: the arguments go to
// the process as they are. stdin is /dev/null so the child cannot read the
// MCP stream; stdout and stderr are captured together.
function runMacOps(argv) {
  var task = $.NSTask.alloc.init;
  var pipe = $.NSPipe.pipe;
  task.launchPath = macOpsBin;
  task.arguments = $(argv);
  task.standardInput = $.NSFileHandle.fileHandleWithNullDevice;
  task.standardOutput = pipe;
  task.standardError = pipe;
  task.launch;
  var data = pipe.fileHandleForReading.readDataToEndOfFile;
  task.waitUntilExit;
  var text = $.NSString.alloc.initWithDataEncoding(data, $.NSUTF8StringEncoding);
  var out = (text && !text.isNil()) ? text.js : '';
  // Colour codes are noise for a model
  out = out.replace(/\u001b\[[0-9;]*m/g, '');
  if (out.length > MAX_OUTPUT_CHARS) {
    out = out.slice(0, MAX_OUTPUT_CHARS) + '\n[output truncated at ' + MAX_OUTPUT_CHARS + ' characters]';
  }
  return { status: Number(task.terminationStatus), output: out };
}

function callTool(id, params) {
  var tool = findTool(params.name);
  if (!tool) {
    // Also the answer for run, purge, restore, install, uninstall, monitor
    replyError(id, -32602, 'Unknown tool: ' + String(params.name));
    return;
  }
  var args = params.arguments === undefined || params.arguments === null ? {} : params.arguments;
  var argv;
  try {
    if (typeof args !== 'object' || Array.isArray(args)) {
      throw new ToolInputError('arguments must be an object');
    }
    var allowed = tool.inputSchema.properties;
    Object.keys(args).forEach(function (key) {
      if (!Object.prototype.hasOwnProperty.call(allowed, key)) {
        throw new ToolInputError('unknown argument: ' + key);
      }
    });
    argv = tool.argv(args);
  } catch (e) {
    if (e instanceof ToolInputError) {
      reply(id, { content: [{ type: 'text', text: 'Invalid arguments: ' + e.message }], isError: true });
      return;
    }
    throw e;
  }
  var res = runMacOps(argv);
  var text = res.output;
  if (res.status !== 0) {
    text += (text && text.slice(-1) !== '\n' ? '\n' : '') + '[mac-ops ' + argv.join(' ') + ' exited with status ' + res.status + ']';
  }
  reply(id, { content: [{ type: 'text', text: text }], isError: res.status !== 0 });
}

function handleRequest(msg) {
  var id = msg.id;
  var params = msg.params || {};
  switch (msg.method) {
    case 'initialize': {
      var requested = params.protocolVersion;
      var version = PROTOCOL_VERSIONS.indexOf(requested) >= 0 ? requested : PROTOCOL_VERSIONS[0];
      initialized = true;
      reply(id, {
        protocolVersion: version,
        capabilities: { tools: { listChanged: false } },
        serverInfo: { name: 'mac-ops', title: 'mac-ops (read-only)', version: serverVersion },
        instructions: 'Read-only view of mac-ops, a macOS cleanup tool: status, config, past runs, trash contents and a dry-run preview. Nothing here moves, deletes or signals anything; cleanup, restore and purge are done in a terminal with the mac-ops CLI.'
      });
      return;
    }
    case 'ping':
      reply(id, {});
      return;
    case 'tools/list':
    case 'tools/call':
      if (!initialized) {
        replyError(id, -32600, 'Server not initialized: send initialize first');
        return;
      }
      if (msg.method === 'tools/list') {
        reply(id, { tools: toolList() });
      } else {
        if (typeof params.name !== 'string') {
          replyError(id, -32602, 'Invalid params: name must be a string');
          return;
        }
        callTool(id, params);
      }
      return;
    default:
      replyError(id, -32601, 'Method not found: ' + String(msg.method));
  }
}

function handleLine(line) {
  var msg;
  if (/^\s*$/.test(line)) return;
  try {
    msg = JSON.parse(line);
  } catch (e) {
    replyError(null, -32700, 'Parse error');
    return;
  }
  if (msg === null || typeof msg !== 'object' || Array.isArray(msg)) {
    // Batches are not part of MCP since 2025-06-18
    replyError(null, -32600, 'Invalid Request');
    return;
  }
  var hasId = Object.prototype.hasOwnProperty.call(msg, 'id');
  if (msg.jsonrpc !== '2.0' || typeof msg.method !== 'string') {
    // A response from the client (result or error, no method) needs no answer
    if (msg.jsonrpc === '2.0' && msg.method === undefined && hasId &&
        (msg.result !== undefined || msg.error !== undefined)) return;
    replyError(hasId ? msg.id : null, -32600, 'Invalid Request');
    return;
  }
  if (!hasId) {
    // Notifications (notifications/initialized, notifications/cancelled, ...)
    // never get a response
    return;
  }
  try {
    handleRequest(msg);
  } catch (e) {
    logErr('internal error: ' + e);
    replyError(msg.id, -32603, 'Internal error');
  }
}

function decodeUtf8(data) {
  var s = $.NSString.alloc.initWithDataEncoding(data, $.NSUTF8StringEncoding);
  return (s && !s.isNil()) ? s.js : null;
}

// Read stdin until EOF and handle each complete line. Bytes that do not
// decode yet (a UTF-8 sequence split across reads) wait for the next read.
function serve() {
  var stdin = $.NSFileHandle.fileHandleWithStandardInput;
  var pending = $.NSMutableData.alloc.init;
  var text = '';
  var chunk, decoded, nl, eof = false;
  // JXA bridges NSData.length as a string: compare it with Number()
  while (!eof) {
    chunk = stdin.availableData;
    if (Number(chunk.length) === 0) {
      eof = true;
    } else {
      pending.appendData(chunk);
      decoded = decodeUtf8(pending);
      if (decoded === null) continue;
      text += decoded;
      pending = $.NSMutableData.alloc.init;
    }
    if (eof) {
      if (Number(pending.length) > 0) replyError(null, -32700, 'Parse error: input is not UTF-8');
      if (text.length > 0 && text.slice(-1) !== '\n') text += '\n';
    }
    while ((nl = text.indexOf('\n')) >= 0) {
      handleLine(text.slice(0, nl).replace(/\r$/, ''));
      text = text.slice(nl + 1);
    }
  }
}

function run(argv) {
  macOpsBin = argv[0] || '';
  serverVersion = argv[1] || 'unknown';
  if (!macOpsBin || !$.NSFileManager.defaultManager.isExecutableFileAtPath(macOpsBin)) {
    logErr('usage: osascript -l JavaScript server.js <path to bin/mac-ops> <version>');
    $.exit(1);
  }
  serve();
  // Nothing is returned: osascript would print a return value to stdout
}
