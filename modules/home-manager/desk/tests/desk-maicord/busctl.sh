echo "$*" >>"$FAKE/calls"
args=()
for a in "$@"; do [[ $a == --* ]] || args+=("$a"); done
case ${args[0]} in
list) cat "$FAKE/list.json" ;;
get-property)
  f=$FAKE/id.${args[1]}
  [[ -f $f ]] || exit 1
  printf '{"type":"s","data":"%s"}\n' "$(cat "$f")"
  ;;
call)
  case ${args[4]} in
  GetLayout) cat "$FAKE/layout.json" ;;
  Event) ;;
  *) exit 1 ;;
  esac
  ;;
*) exit 1 ;;
esac
