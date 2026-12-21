# Julia API

```@meta
CurrentModule = CallFromCalc
```

The Julia functions of the CallFromCalc package that you might call yourself. The worksheet functions are documented in [Worksheet functions](functions.md).

`using CallFromCalc` makes most of these available by name. `install`, `uninstall`, `status` and `stop` are not exported, as other packages may use such general names, so call them with the package's name in front, as in `CallFromCalc.install()`.

## Installation

```@docs
install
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
stop
```

## Types

```@docs
CalcError
```

The variables `last_question`, `last_answer` and `args_from_calc` are described in [Debugging](debugging.md).
