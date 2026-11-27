# Memory Map — Custom RISC-V SoC

## Address Space Overview

| Region           | Start        | End          | Size  | Description                                                         |
|------------------|--------------|--------------|-------|---------------------------------------------------------------------|
| IMEM             | 0x00000000   | 0x00007FFF   | 32 KB | Instruction memory (read via fetch port)                            |
| Reserved         | 0x00008000   | 0x1FFFFFFF   | —     | Unused                                                              |
| DMEM             | 0x20000000   | 0x20007FFF   | 32 KB | Data memory (RAM)                                                   |
| Reserved         | 0x20008000   | 0x3FFFFFFF   | —     | Unused                                                              |
| MMIO             | 0x40000000   | 0x4000FFFF   | 64 KB | Memory-mapped peripherals (UART, Timer, GPIO, 7-seg, SPI flash, VGA, Keyboard) |
| IMEM write window| 0x50000000   | 0x50007FFF   | 32 KB | SW write port into IMEM (bootloader use)                            |

### IMEM write window (0x50000000)

SW stores to `0x50000000 + word_index * 4` write directly into IMEM instruction words
at the corresponding index. The CPU continues fetching from the normal IMEM read port
(`0x00000000`) without interruption. Used by the UART bootloader to receive a new program
over serial and write it into IMEM without a bitstream rebuild.

Bootloader layout within IMEM:
| Words     | Byte range            | Contents                            |
|-----------|-----------------------|--------------------------------------|
| 0–7679    | 0x0000–0x77FF (30 KB) | User program (uploaded via UART)    |
| 7680–8191 | 0x7800–0x7FFF (2 KB)  | Bootloader code (PC_RESET = 0x7800) |

## MMIO Register Map

### UART (Base: 0x40000000)
| Offset | Register    | Description                  |
|--------|-------------|------------------------------|
| 0x00   | TX_DATA     | Write byte to transmit       |
| 0x04   | RX_DATA     | Read received byte (read clears RX_valid) |
| 0x08   | STATUS      | Bit0=TX_ready, Bit1=RX_valid, Bit2=RX_overrun (clears on RX_DATA read) |

### Timer (Base: 0x40001000)
| Offset | Register    | Description                  |
|--------|-------------|------------------------------|
| 0x00   | COUNTER     | Current counter value        |
| 0x04   | COMPARE     | Interrupt trigger value      |
| 0x08   | CONTROL     | Bit0=enable, Bit1=int_enable |

### GPIO (Base: 0x40002000)
| Offset | Register    | Description                  |
|--------|-------------|------------------------------|
| 0x00   | DIRECTION   | 1=output, 0=input per bit    |
| 0x04   | OUTPUT      | Write output values          |
| 0x08   | INPUT       | Read input values            |

### 7-Segment Display (Base: 0x40003000)
| Offset | Register    | Description                                      |
|--------|-------------|--------------------------------------------------|
| 0x00   | DISPLAY     | 32-bit value shown as 8 hex digits (nibble 0 = rightmost digit, nibble 7 = leftmost) |
| 0x04   | CONTROL     | Bit 0 = enable (0 = all digits off)              |

Scan rate: CLK_FREQ / 4000 (25 kHz period per digit ≈ 4 kHz multiplex rate).
Segments are active-LOW on the Nexys A7 (CA=seg[0] … CG=seg[6], DP always off).

### SPI Flash Controller (Base: 0x40004000)
| Offset | Register | Description                                             |
|--------|----------|----------------------------------------------------------|
| 0x00   | DATA     | Write: start an 8-bit SPI transfer with this byte (only accepted while not busy) |
| 0x04   | STATUS   | Bit0 = `busy` (transfer in progress)                     |

Used by the UART bootloader path for reading/writing the board's SPI configuration flash.

### VGA Text Display (Base: 0x40005000, span 0x40005000–0x4000757F, 9600 bytes)
80×60 character tile VRAM, one 16-bit halfword per tile, tile index = `y*80 + x`
(range 0–4799), register address = `0x40005000 + tile_index * 2`.

| Access | Meaning |
|--------|---------|
| 16-bit store (`SH`) at a tile address | Bits[15:12]=attrib (unused by current driver), Bits[11:8]=color, Bits[7:0]=ASCII code |
| 32-bit load, any address in range | Bit0 = `vram_ready` (0 while a clear is in progress) |

**VGA_CTRL** (`0x40007580`, the word right after the tile window):

| Access | Meaning |
|--------|---------|
| 32-bit store with bit0=1 | Triggers hardware screen clear (fills with spaces); tile writes during the clear are dropped |
| 32-bit load | Bit0 = `vram_ready` (0 while a clear is in progress) |

The clear command lives in its own register so tile data can never trigger it
(a halfword store is replicated into both lanes, so tile bit 15 would otherwise
reach bit 31).

Software driver: `sw/drivers/vga.c/h` (`vga_write_char`, `vga_print_str`, `vga_clear_screen`, ...).

### PS/2 Keyboard (Base: 0x40008000)
| Offset | Register | Description                                                        |
|--------|----------|---------------------------------------------------------------------|
| any    | DATA     | Bits[7:0]=last scan code, Bit8=`kbd_ready` (1 = new code available) |

Reading the register self-clears `kbd_ready`, which also deasserts the CPU's
external interrupt line (`kbd_ready` is wired directly to `irq_m_external`), so
a read acts as the interrupt-clear step as well as the data fetch.

Software driver: `sw/drivers/keyboard.c/h` (`kbd_is_key_pressed`, `kbd_has_char`,
`kbd_get_char_nonblocking`, `kbd_get_char_blocking`, `keyboard_isr_handler`).

## Reset Behavior
- PC starts at `PC_RESET` on reset. The Nexys A7 bootloader build (`nexys_a7_top.sv`, `soc_top.sv`, `cpu.sv`) hard-codes `PC_RESET = 0x00007800`, the start of the bootloader code region.
- Stack pointer initialized to 0x20007FFC (top of the 32 KB DMEM, per `linker.ld` / `linker_boot.ld`: `_stack_top = ORIGIN(DMEM) + LENGTH(DMEM) - 4`)

## Access Alignment Policy
- Byte accesses (`LB`, `LBU`, `SB`) use exact byte addresses.
- Halfword accesses (`LH`, `LHU`, `SH`) align down to an even address (`addr[0] = 0`).
- Word accesses (`LW`, `SW`) align down to a 4-byte boundary (`addr[1:0] = 0`).
