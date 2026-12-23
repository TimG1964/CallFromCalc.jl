# Julia API

```@meta
CurrentModule = CallFromCalc
```

The Julia functions of the CallFromCalc package that you might call yourself. The worksheet functions are documented in [Worksheet functions](functions.md).

`using CallFromCalc` makes most of these available by name. `installme`, `uninstall` and `status` are not exported, so call them with the package's name in front, as in `CallFromCalc.installme()`.

Where CallFromExcel.jl has the same function, the name is the same: see [Differences from CallFromExcel](differences.md).

## Installation

```@docs
installme
register_functions
uninstall
status
```

## Your own worksheet functions

```@docs
@calc
expose_to_calc
```

## Object handles

```@docs
handle_label
handle_count
handle_list
sweep_handles
handle_sweep_threshold
```

## Attaching to a running Julia session

```@docs
serve
stop_server
server_status
display_results
```

## Debugging

See [Debugging](debugging.md) for how to use these.

```@docs
last_question
args_from_calc
last_answer
answer_again
```

## Types

```@docs
CalcError
```
