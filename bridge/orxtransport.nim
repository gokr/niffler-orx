## Nonblocking, bounded TCP transport. The game clock is the only event loop.
import std/[net, nativesockets, posix, os, strutils, json, monotimes, times]

const
  maxLine = 65534
  maxReply = 4 * 1024 * 1024

type
  Client = object
    fd: SocketHandle
    input, output: string
    sent: int
    authenticated: bool
    id: uint64
    lastActivity: MonoTime
  Server* = object
    listener: Socket
    clients: seq[Client]
    token: string
    budget, first: int
    nextId: uint64
  Handler* = proc(verb, args: string; session: uint64): JsonNode
  ClosedHandler* = proc(session: uint64)

proc failure*(message: string): JsonNode = %*{"ok": false, "error": message}

proc close*(server: var Server) =
  for client in server.clients: nativesockets.close(client.fd)
  if server.listener != nil: server.listener.close()
  server = default(Server)

proc start*(server: var Server; port: int; token: string; budget: int) =
  if port notin 1..65535: raise newException(ValueError, "Invalid bridge port")
  if token.len == 0 or token.find({'\r', '\n', '\0'}) >= 0:
    raise newException(ValueError, "Set [MCPBridge] Token in private debug config")
  server.token = token
  server.budget = clamp(budget, 1, 32)
  server.listener = newSocket(buffered = false)
  server.listener.setSockOpt(OptReuseAddr, true)
  server.listener.bindAddr(Port(port), "127.0.0.1")
  server.listener.listen(4)
  server.listener.getFd.setBlocking(false)

proc dispatch(c: var Client; line, token: string; handle: Handler): JsonNode =
  if '\0' in line or '\r' in line: return failure("Invalid request")
  let fields = line.split(' ', 1)
  let verb = fields[0].toUpperAscii
  let args = if fields.len == 2: fields[1].strip(leading = true, trailing = false) else: ""
  if verb == "AUTH":
    c.authenticated = args == token
    if not c.authenticated: return failure("Invalid token")
    return %*{"ok": true}
  if not c.authenticated: return failure("Authentication required")
  handle(verb, args, c.id)

proc transient(): bool = osLastError().int in [EINTR.int, EWOULDBLOCK.int, EAGAIN.int]

proc pump(c: var Client; token: string; remaining: var int; handle: Handler): bool =
  let now = getMonoTime()
  if (now - c.lastActivity).inSeconds >= 30: return false
  if c.output.len == 0 and remaining > 0:
    if '\n' notin c.input:
      var buf: array[8192, char]
      let n = posix.recv(c.fd, addr buf, buf.len, 0)
      if n < 0: return transient()
      if n == 0: return false
      let offset = c.input.len
      c.input.setLen(offset + n)
      copyMem(addr c.input[offset], addr buf, n)
      c.lastActivity = now
    let endLine = c.input.find('\n')
    if endLine < 0: return c.input.len <= maxLine
    if endLine > maxLine: return false
    var line = c.input[0..<endLine]
    c.input.delete(0..endLine)
    line.removeSuffix('\r')
    if line.len == 0: return true
    dec remaining
    try:
      c.output = $c.dispatch(line, token, handle)
    except CatchableError:
      c.output = $failure("Bridge request failed")
    if c.output.len >= maxReply: c.output = $failure("Reply too large; narrow filter")
    c.output.add '\n'
  if c.output.len > 0:
    let n = posix.send(c.fd, addr c.output[c.sent], c.output.len - c.sent, MSG_NOSIGNAL)
    if n < 0: return transient()
    if n == 0: return false
    c.lastActivity = now
    c.sent += n
    if c.sent == c.output.len:
      c.sent = 0
      c.output = ""
  true

proc poll*(server: var Server; handle: Handler; closed: ClosedHandler = nil) =
  for _ in 0..<4:
    let fd = posix.accept(server.listener.getFd, nil, nil)
    if fd == osInvalidSocket: break
    if server.clients.len == 4:
      nativesockets.close(fd)
      continue
    try:
      fd.setBlocking(false)
      inc server.nextId
      server.clients.add Client(fd: fd, id: server.nextId, lastActivity: getMonoTime())
    except OSError:
      nativesockets.close(fd)
  var remaining = server.budget
  if server.clients.len == 0: return
  var dead: set[0..3]
  for offset in 0..<server.clients.len:
    let i = (server.first + offset) mod server.clients.len
    if not server.clients[i].pump(server.token, remaining, handle): dead.incl i
  server.first = (server.first + 1) mod server.clients.len
  for i in countdown(server.clients.high, 0):
    if i in dead:
      let id = server.clients[i].id
      nativesockets.close(server.clients[i].fd)
      server.clients.delete(i)
      if closed != nil: closed(id)
