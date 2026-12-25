// The program Claude Code runs when it asks for a permission. mac/build.sh puts it in Contents/Helpers.
import ClaudeHook
import Foundation

guard CommandLine.arguments.count == 2 else { exit(0) }
exit(ClaudeHook.run(socket: CommandLine.arguments[1]))
