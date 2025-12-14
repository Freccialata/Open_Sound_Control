package Open_Sound_Control

import "core:encoding/endian"
import "core:time"

// OSC 1.0 Spec: https://opensoundcontrol.stanford.edu/spec-1_0.html

// TODO: Assersions should instead return errors

Timetag :: distinct u64be
Osc_Blob :: distinct []u8

// The union of supported OSC types
Type :: union {
	i32be,
	f32be,
	string,
	Osc_Blob,
	Timetag,
}

// NTP Epoch is Jan 1, 1900. Unix Epoch is Jan 1, 1970.
// The difference is ~70 years in seconds.
SECONDS_FROM_1900_TO_1970 :: 2_208_988_800

// Immediate execution tag (special OSC meaning)
TIMETAG_IMMEDIATE :: Timetag(1)

// Convert Odin core:time to OSC Timetag
time_to_timetag :: proc(t: time.Time) -> Timetag {
	// 1. Get Unix seconds and adjust to NTP epoch
	unix_sec := time.to_unix_seconds(t)
	ntp_sec := u64(unix_sec + SECONDS_FROM_1900_TO_1970)

	// 2. Calculate fractional part
	// We need the nanoseconds part of the current second
	// (nanos * 2^32) / 10^9
	nanos := u64(time.duration_nanoseconds(time.diff(time.unix(unix_sec, 0), t)))
	frac := (nanos << 32) / 1_000_000_000

	return Timetag((ntp_sec << 32) | frac)
}

// Get current system time as OSC Timetag
now_timetag :: proc() -> Timetag {
	return time_to_timetag(time.now())
}

// Helper: Get the OSC Type Tag char from a Type value
to_type_tag :: proc(t: Type) -> u8 {
	switch _ in t {
	case i32be:    return 'i'
	case f32be:    return 'f'
	case string:   return 's'
	case Osc_Blob: return 'b'
	case Timetag:  return 't'
	}
	return 0
}

// Helper: Get a default Type value from a tag char
type_tag_to_value :: proc(tag: u8) -> Type {
	switch tag {
	case 'i': return i32be(0)
	case 'f': return f32be(0)
	case 's': return ""
	case 'b': return Osc_Blob{}
	case 't': return Timetag(0)
	}
	return nil
}

// Moves cursor to the next 4-byte boundary
align_cursor :: #force_inline proc(cursor: ^int) {
	// Formula to round up to next multiple of 4: (x + 3) & ~3
	// Or simple loop for clarity:
	for (cursor^ % 4) != 0 {
		cursor^ += 1
	}
}

// Helper: Calculate padding to reach the next 4-byte boundary
// OSC strings are null-terminated, then padded. 
// A string of len 3 becomes 4 bytes (abc\0).
// A string of len 4 becomes 8 bytes (abcd\0\0\0\0).
pad_bytes :: proc(curr_len: int) -> int {
	return (4 - (curr_len % 4)) % 4
}

// ----------------------------------------------------------------------------
// Message Creation
// ----------------------------------------------------------------------------

message_create :: proc(addr: string, buffer: []u8, vars: ..Type) -> ([]u8, int) {
	cursor := 0

	// 1. Write Address Pattern
	assert(len(addr) > 0 && addr[0] == '/', "OSC Address must start with '/'")
	copy(buffer[cursor:], addr)
	cursor += len(addr)
	
	// Add required null terminator
	buffer[cursor] = 0
	cursor += 1
	
	// Pad to 4 bytes
	padding := pad_bytes(cursor)
	for i in 0..<padding {
		buffer[cursor] = 0
		cursor += 1
	}

	// 2. Write Type Tag String
	buffer[cursor] = ','
	cursor += 1
	
	for v in vars {
		buffer[cursor] = to_type_tag(v)
		cursor += 1
	}
	
	// Terminate Type Tag String
	buffer[cursor] = 0
	cursor += 1
	
	// Pad Type Tag String
	padding = pad_bytes(cursor)
	for i in 0..<padding {
		buffer[cursor] = 0
		cursor += 1
	}

	// 3. Write Arguments
	for v in vars {
		switch val in v {
		case i32be:
			endian.put_i32(buffer[cursor:], .Big, i32(val))
			cursor += size_of(i32)
			
		case f32be:
			endian.put_f32(buffer[cursor:], .Big, f32(val))
			cursor += size_of(f32)
			
		case Timetag:
			endian.put_u64(buffer[cursor:], .Big, u64(val))
			cursor += size_of(u64)

		case string:
			// String: Chars + Null + Padding
			copy(buffer[cursor:], val)
			cursor += len(val)
			buffer[cursor] = 0 // Mandatory null
			cursor += 1
			
			padding := pad_bytes(cursor)
			for i in 0..<padding {
				buffer[cursor] = 0
				cursor += 1
			}

		case Osc_Blob:
			// Blob: Size (i32) + Data + Padding
			size := i32(len(val))
			endian.put_i32(buffer[cursor:], .Big, size)
			cursor += size_of(i32)
			
			copy(buffer[cursor:], string(val))
			cursor += len(val)
			
			padding := pad_bytes(cursor) // Blobs just pad to 4 bytes, no extra null mandatory if aligned
			for i in 0..<padding {
				buffer[cursor] = 0
				cursor += 1
			}
		}
	}

	return buffer[:cursor], len(vars)
}

// ----------------------------------------------------------------------------
// Message Parsing
// ----------------------------------------------------------------------------

// Returns:
// - address: A string view into osc_buffer (valid as long as buffer is valid)
// - args_count: The number of arguments successfully parsed into args_buffer
message_parse :: proc(osc_buffer: []u8, args_buffer: []Type) -> (address: string, args_count: int) {
	if len(osc_buffer) == 0 || osc_buffer[0] != '/' { return "", 0 }

	cursor := 0

	// 1. Read Address (Zero-Copy)
	addr_start := cursor
	for cursor < len(osc_buffer) && osc_buffer[cursor] != 0 {
		cursor += 1
	}
	// Cast slice to string directly (creates a view, no allocation)
	address = string(osc_buffer[addr_start:cursor])
	
	cursor += 1 // Skip null terminator
	align_cursor(&cursor)

	// 2. Check for Arguments
	if cursor >= len(osc_buffer) || osc_buffer[cursor] != ',' {
		return address, 0
	}
	cursor += 1 // Skip ','

	// Scan Type Tags
	tag_start := cursor
	for cursor < len(osc_buffer) && osc_buffer[cursor] != 0 {
		cursor += 1
	}
	tags := osc_buffer[tag_start:cursor]
	
	cursor += 1 // Skip null terminator
	align_cursor(&cursor)

	// 3. Parse Arguments
	for tag, i in tags {
		if args_count >= len(args_buffer) {
			break // Output buffer full
		}

		switch tag {
		case 'i':
			val, ok := endian.get_i32(osc_buffer[cursor:], .Big)
            assert(ok)
			args_buffer[args_count] = i32be(val)
			cursor += 4
			
		case 'f':
			val, ok := endian.get_f32(osc_buffer[cursor:], .Big)
            assert(ok)
			args_buffer[args_count] = f32be(val)
			cursor += 4
			
		case 't':
			val, ok := endian.get_u64(osc_buffer[cursor:], .Big)
            assert(ok)
			args_buffer[args_count] = Timetag(val)
			cursor += 8
			
		case 's':
			str_start := cursor
			for cursor < len(osc_buffer) && osc_buffer[cursor] != 0 {
				cursor += 1
			}
			// Zero-Copy: Return view into buffer
			args_buffer[args_count] = string(osc_buffer[str_start:cursor])
			
			cursor += 1 // Skip null
			align_cursor(&cursor)
			
		case 'b':
            size_i32, ok := endian.get_i32(osc_buffer[cursor:], .Big)
            assert(ok)
			size := int(size_i32)
			cursor += 4
			// Zero-Copy: Return slice of buffer
			blob_view := osc_buffer[cursor : cursor+size]
			args_buffer[args_count] = Osc_Blob(blob_view)
			
			cursor += size
			align_cursor(&cursor)
		}
		args_count += 1
	}

	return address, args_count
}

// ----------------------------------------------------------------------------
// Tests
// ----------------------------------------------------------------------------

import "core:testing"

@(test)
test_osc_roundtrip :: proc(t: ^testing.T) {
	buf: [128]u8
	addr := "/osc/test"
	i_val := i32be(123)
	f_val := f32be(456.78)
	s_val := "hello"
    my_blob_data := []u8{0xDE, 0xAD, 0xBE, 0xEF}
    now_ttag := now_timetag()

	msg, input_vars := message_create(addr, buf[:], i_val, f_val, s_val, Osc_Blob(my_blob_data), now_ttag)

    args: [32]Type
	parsed_addr, args_count := message_parse(msg, args[:])

	testing.expect_value(t, parsed_addr, addr)
    testing.expect_value(t, args_count, input_vars)
	testing.expect_value(t, args[0].(i32be), i_val)
	testing.expect_value(t, args[1].(f32be), f_val)
	testing.expect_value(t, args[2].(string), s_val)
	testing.expect_value(t, string(args[3].(Osc_Blob)), string(my_blob_data))
	testing.expect_value(t, args[4].(Timetag), now_ttag)
}
