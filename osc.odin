package Open_Sound_Control

import "core:fmt"
import "core:mem"
import "core:strings"
import "core:encoding/endian"

// CONT: https://opensoundcontrol.stanford.edu/spec-1_0.html#OSC_Messages
// CONT: https://odin-lang.org/docs/overview/

Timetag :: distinct u64be
Osc_Blob :: distinct []u8

Type :: union {
    i32be,
    Timetag,
    f32be,
    string,
    Osc_Blob,
}

to_type_tag :: proc(t: Type) -> u8 {
    switch _ in t {
    case i32be:
        return 'i'
    case Timetag:
        return 't'
    case f32be:
        return 'f'
    case string:
        return 's'
    case Osc_Blob:
        return 'b'
    }
    unreachable()
}

type_tag_to :: proc(tag: u8) -> Type {
    switch tag {
    case 'i':
        return i32be(0)
    case 't':
        return Timetag(0)
    case 'f':
        return f32be(0)
    case 's':
        return ""
    case 'b':
        return Osc_Blob{}
    }
    unreachable()
}

// Slices must be multiple of 32, align with 0-3 additional \0 bytes
padding :: #force_inline proc "contextless"(len_to_pad: int) -> int {
    return 4 - len_to_pad % 4
}

message_create :: proc(addr: string, buffer: []u8, vars: ..Type) -> []u8 {
    cursor := 0
    buffer_builder := buffer[cursor:]

    assert(addr[0] == '/', "Osc Address is not a valid pattern. String should start with '/'")
    copy(buffer_builder, transmute([]u8)addr)
    cursor += len(addr) + padding(len(addr))

    buffer[cursor] = ','
    cursor += size_of(u8)
    for v in vars {
        buffer_builder = buffer[cursor:]
        buffer[cursor] = to_type_tag(v)
        cursor += size_of(u8)
    }
    cursor += padding(cursor)

    for v in vars {
        buffer_builder = buffer[cursor:]
		switch vy in v {
        case i32be:
            if !endian.put_i32(buffer_builder, .Big, i32(vy)) {
                fmt.eprintln("Could not put_i32", #location())
                continue
            }
            cursor += size_of(i32be)
        case Timetag:
            fmt.eprintln("message_create(): Timetag not supported", #location())
            continue
        case f32be:
            if !endian.put_f32(buffer_builder, .Big, f32(vy)) {
                fmt.eprintln("Could not put_f32", #location())
                continue
            }
            cursor += size_of(f32be)
        case string:
            copy(buffer_builder, transmute([]u8)vy)
            cursor += len(vy) + padding(len(vy))
        case Osc_Blob:
            endian.put_i32(buffer_builder, .Big, i32(len(vy)))
            copy(buffer_builder, cast([]u8)vy)
            cursor += len(vy) + padding(len(vy))
        }
    }
    assert(cursor*8 % 32 == 0)
    return buffer[:cursor]
}

message_parse :: proc(osc_buffer: []u8, alloc := context.allocator) -> (string, []Type) {
    assert(osc_buffer[0] == '/', "Osc Message must begin with /")

    osc_address_builder, err := strings.builder_make(0, len(osc_buffer), alloc)
    if err != nil {
        fmt.eprintln("Unable to create builder")
        return "", []Type{}
    }

    cursor := 0
    for osc_buffer[cursor] != 0 {
        strings.write_byte(&osc_address_builder, osc_buffer[cursor])
        cursor += 1
    }

    for osc_buffer[cursor] == 0 {
        cursor += 1
    }

    out: []Type
    number_of_values := 0
    if osc_buffer[cursor] == ',' {
        cursor += 1
        cursor_state := cursor
        for osc_buffer[cursor] != 0 {
            cursor += 1
            number_of_values += 1
        }
        out = make([]Type, number_of_values, alloc)
        cursor = cursor_state
        idx := 0
        for osc_buffer[cursor] != 0 {
            // FIXME
            // Panic: Invalid type conversion: '[]u8' to 'Type' for procedure 'osc::type_tag_to'
            out[idx] = type_tag_to(osc_buffer[cursor])
            idx += 1
            cursor += 1
        }
        for osc_buffer[cursor] == 0 {
            cursor += 1
        }
    } else {
        // Parse manually
        // out = make([]Type, number_of_values, alloc)
    }

    return strings.to_string(osc_address_builder), out
}

////////////////////////////////////////////////////////////////////
// Tests
////////////////////////////////////////////////////////////////////

import "core:testing"
import "core:log"

@(test)
main_test :: proc(t: ^testing.T) {
    defer free_all(context.temp_allocator)

    testing.expect(t, to_type_tag(i32be(12)) == 'i')
    testing.expect(t, to_type_tag(11.2) == 'f')

    test_buffer := [64]u8{}
    msg := message_create("/slider", test_buffer[:], Osc_Blob{36, 37, 38}, i32be(12), 6.3, "message string")
    testing.expect(t, len(msg)*8%32==0)
    log.infof("OSC msg: %s with LEN %d\n%v", msg, len(msg), msg)

    {
        defer free_all(context.temp_allocator)
        addr, vals := message_parse(msg, context.temp_allocator)
        log.info(addr, vals)
    }
}

@(test)
test_strings :: proc(t: ^testing.T) {
    // As seen: https://opensoundcontrol.stanford.edu/spec-1_0-examples.html
    test_addr :: "/some"
    {
    test_str :: "OSC"
    testing.expect(t, to_type_tag(test_str) == 's')

    test_buffer: [32]u8
    msg := message_create(test_addr, test_buffer[:], test_str)
    testing.expect(t, len(msg)*8%32==0)
    testing.expect_value(t, len(msg), 16)
    testing.expect_value(t, string(msg[12:12+len(test_str)]), test_str)
    }
    {
    test_str :: "data"
    testing.expect(t, to_type_tag(test_str) == 's')

    test_buffer: [32]u8
    msg := message_create(test_addr, test_buffer[:], test_str)
    testing.expect(t, len(msg)*8%32==0)
    testing.expect_value(t, len(msg), 20)
    testing.expect_value(t, string(msg[12:12+len(test_str)]), test_str)
    }
}
