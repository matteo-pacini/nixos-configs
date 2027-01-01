# The key bindings of the workbench layout, in herdr-app's keys.json. One
# terminal is on screen at a time, so no key splits it, zooms it, moves between
# panes or names a tab, which nothing shows. Keys that closed a pane or a tab
# ask the status-bar mod, which closes the terminal on screen: with a sub-agent
# there, Herdr's own commands would close the agent it is shown in. Every other
# binding is left as it is.

def command: if type == "object" then .command else tostring | split(":")[0] end;

.global |= (
  with_entries(
    select(.value | command | test("^(pane\\.(split|zoom|go|swap|resize)|tab\\.rename)$") | not)
    | if .value | command | IN("pane.close", "tab.close") then .value = "status-bar.close" else . end
  )
  | .["ctrl-`"] = "status-bar.float"
)
