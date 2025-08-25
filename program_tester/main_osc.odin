package main

import osc "shared:Open_Sound_Control"
import "core:fmt"

main :: proc() {
    buffer := [64]u8{}
    some_value :: 15.5
    msg := osc.message_create("/address", buffer[:], some_value)
    fmt.println("OSC message:", msg)
}
