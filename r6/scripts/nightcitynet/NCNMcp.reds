// NCNMcp.reds — the hook lua_eval runs through (docs/design/mcp-console.md §5).
//
// The DLL makes an NCNMcp and calls Poke on the game thread; CET observes it (cet/debug/McpConsole.lua)
// and runs the agent's snippet there. An instance method: a script class's STATIC is filed as a global
// `NCNMcp::Poke`, so the class holds nothing and CET cannot Observe it (in game, 2026-10-03).

public class NCNMcp {
  public func Poke(id: String) -> Bool {
    return true;
  }
}
