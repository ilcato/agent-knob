// Claude Code's PermissionRequest hook. The first argument is the bridge's socket.
import ClaudeHook
import Foundation

guard CommandLine.arguments.count == 2 else { exit(0) }
exit(ClaudeHook.run(socket: CommandLine.arguments[1]))
