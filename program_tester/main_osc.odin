package main

import osc "shared:Open_Sound_Control"
import "core:fmt"

main :: proc() {
    buffer := [64]u8{}
    some_value :: 15.5
    msg, vars_count := osc.message_create("/address", buffer[:], some_value)
    fmt.printfln("OSC message: %v | OSC variables count: %v", msg, vars_count)
}
