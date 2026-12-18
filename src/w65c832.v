// W65C832 FPGA Soft Processor
//  Author: Michael Kohn
//   Email: mike@mikekohn.net
//     Web: https://www.mikekohn.net/
//   Board: iceFUN iCE40 HX8K
// License: MIT
//
// Copyright 2024-2025 by Michael Kohn

`include "addressing_mode.vinc"
`include "reg_mode.vinc"

module w65c832
(
`ifndef TANG_NANO
  output [7:0] leds,
  output [3:0] column,
`endif
  input raw_clk,
  //output windbond_reset,
  //output windbond_wp,
  //output windbond_di,
  //input  windbond_do,
  //output windbond_clk,
  //output windbond_cs,
  output sd_card_di,
  input  sd_card_do,
  output sd_card_clk,
  output sd_card_cs,
  output speaker_p,
  output speaker_m,
  output ioport_0,
  output ioport_1,
  output ioport_2,
  output ioport_3,
  output ioport_4,
  input  button_reset,
  input  button_halt,
  input  button_program_select,
  input  button_0,
  output spi_clk_0,
  output spi_mosi_0,
  input  spi_miso_0,
  output spi_cs_1,
  output spi_clk_1,
  output spi_mosi_1,
  input  spi_miso_1,
  output uart_tx_0,
  input  uart_rx_0
);

`ifndef TANG_NANO
// iceFUN 8x4 LEDs used for debugging.
reg [7:0] leds_value;
reg [3:0] column_value;

assign leds = leds_value;
assign column = column_value;
`endif

// Memory bus (ROM, RAM, peripherals).
reg [23:0] mem_address = 0;
reg [7:0]  mem_write = 0;
wire [7:0] mem_read;
reg mem_write_enable = 0;
reg mem_bus_enable = 0;
reg mem_bus_reset = 1;
wire mem_bus_halted;

// FIXME: Can remove this later.
//reg was_ever_halted = 0;

// Clock.
reg [21:0] count = 0;
reg [5:0]  state = 0;
reg [5:0]  next_state = 0;
reg [5:0]  wb_state = 0;
reg [2:0] clock_div;
reg [14:0] delay_loop;
wire clk;

// Lower this (down to one) to increase speed.
assign clk = clock_div[0];

// Registers and stack.
// A, X, Y.
// Stack Pointer.
// Direct Register.
// Program Bank Register pbr (also called K).
// Data Bank Register dbr.
reg [31:0] reg_a;
reg [31:0] reg_x;
reg [31:0] reg_y;
reg [15:0] sp;
reg [15:0] dr;
reg [7:0] pbr;
reg [7:0] dbr;

wire [2:0] size_m;
wire [2:0] size_x;
wire is_emulation_8;
wire is_emulation_16;

reg [2:0] size_imm;
//reg [2:0] size_wb;

//assign size_m = flag_m == 1 ? SIZE_8 : (flag_e8  == 0 ? SIZE_16 : SIZE_32);
//assign size_x = flag_x == 1 ? SIZE_8 : (flag_e16 == 0 ? SIZE_32 : SIZE_16);

assign is_emulation_8  = flag_e8 == 1 && flag_e16 == 1;
assign is_emulation_16 = flag_e8 == 0 && flag_e16 == 1;

wire [3:0] size_setting;
assign size_setting = { flag_e16, flag_e8, flag_m, flag_x };

// Program counter, instruction, effective address.
reg [7:0]  instruction;
reg [7:0]  bank = 0;
reg [15:0] pc = 0;
reg [23:0] ea = 0;
reg [15:0] ea_indirect;
// 1 while ea is a direct-page, stack or program-bank address, whose
// multi-byte operands wrap inside the bank; 0 for a data-bank address (see ea_byte).
reg ea_wrap = 1;

wire [1:0] cc;
wire [2:0] bbb;
wire [2:0] aaa;
assign cc  = instruction[1:0];
assign bbb = instruction[4:2];
assign aaa = instruction[7:5];

// reg_x or reg_y for indexed.
reg [31:0] offset;

// Used for ALU.
reg [31:0] source;
reg [31:0] temp;
reg [32:0] result;
reg wb;
reg is_sub;
reg affects_c;
reg affects_v;
reg affects_n;

// Used for MVP, MVN.
reg [7:0] block_source;
//reg [23:0] block_source;
//reg [15:0] block_destination;

// Addressing mode.
wire [3:0] addressing_mode;
wire [2:0] extra_bytes;
reg  [1:0] indirect_count;
reg  [1:0] indirect_total;
reg  [2:0] absolute_count;
reg  [2:0] immediate_count;
reg  [2:0] push_count;
reg  [2:0] pop_count;
reg  [2:0] wb_count;

// Branches.
reg do_branch;
reg long_branch;
reg [7:0] branch_offset;

// Flags.
parameter FLAG_PENDING_INTERRUPT = 10;
parameter FLAG_E16 = 9;
parameter FLAG_E8  = 8;
parameter FLAG_N   = 7;
parameter FLAG_V   = 6;
parameter FLAG_M   = 5;
parameter FLAG_X   = 4;
parameter FLAG_D   = 3;
parameter FLAG_I   = 2;
parameter FLAG_Z   = 1;
parameter FLAG_C   = 0;

parameter FLAG_B   = 4;

reg [10:0] flags;

wire flag_pending_interrupt;
wire flag_e16;
wire flag_e8;
wire flag_n;
wire flag_v;
wire flag_m;
wire flag_x; // flag_b in 8 bit emulation mode.
wire flag_d;
wire flag_i;
wire flag_z;
wire flag_c;

// in emulation mode the stack stays in page 1 (S = 01xx), as on the
// 6502/65C02/65816 (S used to run from 0x0100 down to 0x00ff).
wire [15:0] sp_dec = is_emulation_8 ? { 8'h01, sp[7:0] - 8'd1 } : sp - 16'd1;
wire [15:0] sp_inc = is_emulation_8 ? { 8'h01, sp[7:0] + 8'd1 } : sp + 16'd1;

assign flag_pending_interrupt = flags[FLAG_PENDING_INTERRUPT];
assign flag_e16 = flags[FLAG_E16];
assign flag_e8  = flags[FLAG_E8];
assign flag_n   = flags[FLAG_N];
assign flag_v   = flags[FLAG_V];
assign flag_m   = flags[FLAG_M];
assign flag_x   = flags[FLAG_X];
assign flag_d   = flags[FLAG_D];
assign flag_i   = flags[FLAG_I];
assign flag_z   = flags[FLAG_Z];
assign flag_c   = flags[FLAG_C];

// Debug.
//reg [7:0] debug_0 = 0;
//reg [7:0] debug_1 = 0;
//reg [7:0] debug_2 = 0;
//reg [7:0] debug_3;

parameter STATE_RESET             = 0;
parameter STATE_DELAY_LOOP        = 1;
parameter STATE_FETCH_OP_0        = 2;
parameter STATE_FETCH_OP_1        = 3;
parameter STATE_DECODE            = 4;

parameter STATE_FETCH_INDIRECT_0  = 5;
parameter STATE_FETCH_INDIRECT_1  = 6;
parameter STATE_FETCH_INDIRECT_2  = 7;
parameter STATE_FETCH_INDIRECT_3  = 8;
parameter STATE_FETCH_INDIRECT_Y  = 9;
parameter STATE_FETCH_ABSOLUTE_0  = 10;
parameter STATE_FETCH_ABSOLUTE_1  = 11;
parameter STATE_FETCH_DIRECT_PAGE = 12;
parameter STATE_FETCH_STACK_INDEXED = 13;
parameter STATE_FETCH_INDEXED     = 14;
parameter STATE_FETCH_IMMEDIATE_0 = 15;
parameter STATE_FETCH_IMMEDIATE_1 = 16;

parameter STATE_EXECUTE_00_0      = 17;
parameter STATE_EXECUTE_00_1      = 18;

parameter STATE_EXECUTE_01_0      = 19;
parameter STATE_EXECUTE_01_1      = 20;

parameter STATE_EXECUTE_10_0      = 21;
parameter STATE_EXECUTE_10_1      = 22;

parameter STATE_WRITEBACK_A       = 23;
parameter STATE_WRITEBACK_X       = 24;
parameter STATE_WRITEBACK_Y       = 25;

parameter STATE_WRITEBACK_MEM_P   = 26;
parameter STATE_WRITEBACK_MEM_0   = 27;
parameter STATE_WRITEBACK_MEM_1   = 28;

parameter STATE_BRANCH_0          = 29;
parameter STATE_BRANCH_1          = 30;

parameter STATE_SET_FLAGS_0       = 31;
parameter STATE_SET_FLAGS_1       = 32;

parameter STATE_PUSH_0            = 33;
parameter STATE_PUSH_1            = 34;
parameter STATE_PUSH_2            = 35;

parameter STATE_POP_0             = 36;
parameter STATE_POP_1             = 37;
parameter STATE_POP_WB            = 38;

parameter STATE_JUMP_LONG         = 39;
parameter STATE_CALC_PER          = 40;
parameter STATE_CALC_PEI_0        = 41;
parameter STATE_CALC_PEI_1        = 42;

parameter STATE_RTI_0             = 43;
parameter STATE_RTI_1             = 44;

parameter STATE_STZ               = 45;

parameter STATE_MOVE_BLOCK_0      = 46;
parameter STATE_MOVE_BLOCK_1      = 47;
parameter STATE_MOVE_BLOCK_2      = 48;
parameter STATE_MOVE_BLOCK_3      = 49;
parameter STATE_MOVE_BLOCK_4      = 50;
parameter STATE_MOVE_BLOCK_5      = 51;

parameter STATE_TEST_BITS         = 52;

parameter STATE_JMP_ABS_0         = 53;
parameter STATE_JMP_ABS_1         = 54;
parameter STATE_JMP_ABS_2         = 55;
parameter STATE_JMP_ABS_3         = 56;
parameter STATE_DECIMAL           = 57; // decimal ADC/SBC, one BCD digit per step

parameter STATE_ERROR             = 62;
parameter STATE_HALTED            = 63;

// Instruction format: aaabbbcc

// c = 00 aaa = op, bbb = mode
parameter OP_TSB     = 3'b000;
parameter OP_TRB     = 3'b000;

// c = 00 aaa = op, bbb = mode
parameter OP_BIT     = 3'b001;
parameter OP_JMP     = 3'b010; // jmp ADDRESS
parameter OP_JMP_IND = 3'b011; // jmp (ADDRESS)
parameter OP_STY     = 3'b100;
parameter OP_LDY     = 3'b101;
parameter OP_CPY     = 3'b110;
parameter OP_CPX     = 3'b111;

parameter OP_BPL     = 3'b000;
parameter OP_BMI     = 3'b001;
parameter OP_BVC     = 3'b010;
parameter OP_BVS     = 3'b011;
parameter OP_BCC     = 3'b100;
parameter OP_BCS     = 3'b101;
parameter OP_BNE     = 3'b110;
parameter OP_BEQ     = 3'b111;

// cc = 00, bbb = 000.
parameter OP_BRK = 3'b000; // _000_00;
parameter OP_JSR = 3'b001; // _000_00;
parameter OP_RTI = 3'b010; // _000_00;
parameter OP_RTS = 3'b011; // _000_00;
parameter OP_BRA = 3'b100; // _000_00;

// cc = 00, b = 001.
parameter OP_MVP = 3'b010; // _001_00;

// cc = 00, bbb = 010.
parameter OP_PHP = 3'b000; // _010_00;
parameter OP_PLP = 3'b001; // _010_00;
parameter OP_PHA = 3'b010; // _010_00;
parameter OP_PLA = 3'b011; // _010_00;
parameter OP_DEY = 3'b100; // _010_00;
parameter OP_TAY = 3'b101; // _010_00;
parameter OP_INY = 3'b110; // _010_00;
parameter OP_INX = 3'b111; // _010_00;

// cc = 00, b = 101.
parameter OP_MVN = 3'b010; // _101_00;
parameter OP_STZ = 3'b011; // _101_00;
parameter OP_PEI = 3'b110; // _101_00;
parameter OP_PEA = 3'b111; // _101_00;

// cc = 00, b = 110.
parameter OP_CLC = 3'b000; // _110_00;
parameter OP_SEC = 3'b001; // _110_00;
parameter OP_CLI = 3'b010; // _110_00;
parameter OP_SEI = 3'b011; // _110_00;
parameter OP_TYA = 3'b100; // _110_00;
parameter OP_CLV = 3'b101; // _110_00;
parameter OP_CLD = 3'b110; // _110_00;
parameter OP_SED = 3'b111; // _110_00;

// cc = 00, b = 011.
parameter OP_JMP_ABS   = 3'b011; // _111_00;

// cc = 00, b = 111.
parameter OP_JMPL      = 3'b010; // _111_00;
parameter OP_JMP_ABS_X = 3'b011; // _111_00;
parameter OP_JSR_ABS_X = 3'b111; // _111_00;

// cc = 01 aaa = op, bbb = mode
parameter OP_ORA = 3'b000;
parameter OP_AND = 3'b001;
parameter OP_EOR = 3'b010;
parameter OP_ADC = 3'b011;
parameter OP_STA = 3'b100;
parameter OP_LDA = 3'b101;
parameter OP_CMP = 3'b110;
parameter OP_SBC = 3'b111;

parameter OP_BIT_IMM = 3'b100; // _010_01

// cc = 10, b = 000. (65C816)
parameter OP_COP = 3'b000; // _000_10;
parameter OP_JSL = 3'b001; // _000_10;
parameter OP_WDM = 3'b010; // _000_10;
parameter OP_PER = 3'b011; // _000_10;
parameter OP_BRL = 3'b100; // _000_10;
parameter OP_REP = 3'b110; // _000_10;
parameter OP_SEP = 3'b111; // _000_10;

// cc = 10 aaa = op, bbb = mode
parameter OP_ASL = 3'b000;
parameter OP_ROL = 3'b001;
parameter OP_LSR = 3'b010;
parameter OP_ROR = 3'b011;
parameter OP_STX = 3'b100;
parameter OP_LDX = 3'b101;
parameter OP_DEC = 3'b110;
parameter OP_INC = 3'b111;

parameter OP_DEC_A = 3'b001; // _110_10
parameter OP_INC_A = 3'b000; // _110_10

// cc = 10, b = 010.
parameter OP_TXA = 3'b100; // _010_10;
parameter OP_TAX = 3'b101; // _010_10;
parameter OP_DEX = 3'b110; // _010_10;
parameter OP_NOP = 3'b111; // _010_10;

// cc = 10, b = 110.
parameter OP_PHY = 3'b010; // _110_10;
parameter OP_PLY = 3'b011; // _110_10;
parameter OP_TXS = 3'b100; // _110_10;
parameter OP_TSX = 3'b101; // _110_10;
parameter OP_PHX = 3'b110; // _110_10;
parameter OP_PLX = 3'b111; // _110_10;

// cc = 10, b = 111.
parameter OP_STZ_2 = 3'b100; // _111_10;

// cc = 11, b = 010.
parameter OP_PHD = 3'b000; // _010_11;
parameter OP_PLD = 3'b001; // _010_11;
parameter OP_PHK = 3'b010; // _010_11;
parameter OP_RTL = 3'b011; // _010_11;
parameter OP_PHB = 3'b100; // _010_11;
parameter OP_PLB = 3'b101; // _010_11;
parameter OP_WAI = 3'b110; // _010_11;
parameter OP_XBA = 3'b111; // _010_11;

// cc = 11, b = 110.
parameter OP_TCS = 3'b000; // _110_11;
parameter OP_TSC = 3'b001; // _110_11;
parameter OP_TCD = 3'b010; // _110_11;
parameter OP_TDC = 3'b011; // _110_11;
parameter OP_TXY = 3'b100; // _110_11;
parameter OP_TYX = 3'b101; // _110_11;
parameter OP_STP = 3'b110; // _110_11;
parameter OP_XCE = 3'b111; // _110_11;

// This block is simply a clock divider for the raw_clk.
always @(posedge raw_clk) begin
  count <= count + 1;
  clock_div <= clock_div + 1;
end

`ifndef TANG_NANO

// Debug: This block simply drives the 8x4 LEDs.
always @(posedge raw_clk) begin
  case (count[9:7])
    //3'b000:  begin column_value <= 4'b0111; leds_value <= ~dbr[7:0];   end
    3'b000:  begin column_value <= 4'b0111; leds_value <= ~reg_y[7:0]; end
    //3'b000:  begin column_value <= 4'b0111; leds_value <= ~reg_a[23:16]; end
    //3'b000:  begin column_value <= 4'b0111; leds_value <= ~reg_x[7:0]; end
    //3'b000:  begin column_value <= 4'b0111; leds_value <= ~ea[23:16]; end
    //3'b000:  begin column_value <= 4'b0111; leds_value <= ~sp[7:0];   end
    3'b010:  begin column_value <= 4'b1011; leds_value <= ~reg_y[15:8]; end
    //3'b010:  begin column_value <= 4'b1011; leds_value <= ~reg_a[31:24]; end
    //3'b000:  begin column_value <= 4'b0111; leds_value <= ~reg_x[7:0];   end
    //3'b010:  begin column_value <= 4'b1011; leds_value <= ~reg_x[15:8]; end
    //3'b010:  begin column_value <= 4'b1011; leds_value <= ~result[31:24]; end
    //3'b010:  begin column_value <= 4'b1011; leds_value <= ~sp[15:8];   end
    //3'b010:  begin column_value <= 4'b1011; leds_value <= ~reg_x[7:0];   end
    //3'b010:  begin column_value <= 4'b1011; leds_value <= ~flags[7:0];   end
    //3'b010:  begin column_value <= 4'b1011; leds_value <= ~pc[15:8];   end
    //3'b010:  begin column_value <= 4'b1011; leds_value <= ~{ flag_e16, flag_e8, size_x };   end
    //3'b010:  begin column_value <= 4'b1011; leds_value <= ~{ was_ever_halted };   end
    3'b100:  begin column_value <= 4'b1101; leds_value <= ~pc[7:0]; end
    3'b110:  begin column_value <= 4'b1110; leds_value <= ~state;   end
    default: begin column_value <= 4'b1111; leds_value <= 8'hff;    end
  endcase
end
`endif

// N and Z from a value of the given size (used by the pull instructions).
task set_nz(input [31:0] v, input [2:0] size);
  begin
    case (size)
      SIZE_8:  begin flags[FLAG_Z] <= v[7:0]  == 0; flags[FLAG_N] <= v[7];  end
      SIZE_16: begin flags[FLAG_Z] <= v[15:0] == 0; flags[FLAG_N] <= v[15]; end
      default: begin flags[FLAG_Z] <= v[31:0] == 0; flags[FLAG_N] <= v[31]; end
    endcase
  end
endtask

// BRK/COP entry. Skips the signature byte, pushes (PBR,) PC and P, sets
// I, clears D (65C02/65816), PBR = 0, then PUSH_2 reads the vector at ea.
// The vector depends on the mode (W65C832 datasheet Table 6-2):
//   6502 emulation (E16 = E8 = 1):  vec_emu  (COP $FFF4, BRK $FFFE)
//   65816 mode (E16 = 1, E8 = 0):   vec_816  (COP $FFE4, BRK $FFE6)
//   65832 native (E16 = 0):         vec_832  (COP $FFD4, BRK $FFD6)
// ABORT $FFD8, NMI $FFDA and IRQ $FFDE of the 65832 table are not used: the
// core has no interrupt inputs.
task begin_interrupt(input [15:0] vec_emu, input [15:0] vec_816, input [15:0] vec_832);
  begin
    if (is_emulation_8) begin
      result <= { 8'h00, pc + 16'd1, flags[7:0] | 8'h30 };
      size_imm <= 3;
      ea <= { 8'h00, vec_emu };
    end else begin
      result <= { pbr, pc + 16'd1, flags[7:0] };
      size_imm <= 4;
      ea <= { 8'h00, flag_e16 ? vec_816 : vec_832 };
    end
    pc <= pc + 1;
    flags[FLAG_I] <= 1;
    flags[FLAG_D] <= 0;
    pbr <= 0;
    state <= STATE_PUSH_0;
  end
endtask

// decimal mode ADC/SBC for 8, 16 and 32-bit operands. Digit by digit,
// following the 65C816 (Bruce Clark, "Decimal Mode", 6502.org):
//   ADC: s = a + b + c; if s >= 10 then digit = s + 6, carry 1.
//        V from the signed sum before the top digit is adjusted (his Seq. 2).
//   SBC: s = a - b - borrow; if s < 0 then digit = s - 6, borrow 1 (Seq. 3).
//        C and V are those of the binary subtraction.
// N and Z come from the value (65C02/65816).
// STATE_EXECUTE_01_1 computes the binary result as usual; with D = 1 the
// core then runs STATE_DECIMAL once per BCD digit (2, 4 or 8 steps, low digit
// first) and goes on to WRITEBACK_A, where dec_c/dec_v replace C and V. (All
// digits in one combinational function made an 8-digit carry chain that
// limited the clock to about 17 MHz on a Gowin GW1NR-9.)
reg dec_op;     // this instruction is a decimal ADC/SBC
reg dec_c;      // decimal C (6502 meaning: 1 = carry / no borrow)
reg dec_v;      // decimal V
reg dec_cy;     // digit carry (ADC) or borrow (SBC) into digit dec_i
reg [2:0] dec_i;
wire       dec_sub = (aaa == OP_SBC);
wire [3:0] dec_a_d = temp[{ dec_i, 2'b00 } +: 4];
wire [3:0] dec_b_d = source[{ dec_i, 2'b00 } +: 4];
wire [5:0] dec_t = dec_sub ? { 2'b00, dec_a_d } - { 2'b00, dec_b_d } - { 5'd0, dec_cy }
                           : { 2'b00, dec_a_d } + { 2'b00, dec_b_d } + { 5'd0, dec_cy };
wire       dec_adj = dec_sub ? dec_t[5] : (dec_t >= 6'd10);
wire [3:0] dec_r_d = dec_sub ? (dec_adj ? dec_t[3:0] - 4'd6 : dec_t[3:0])
                             : (dec_adj ? dec_t[3:0] + 4'd6 : dec_t[3:0]);
wire       dec_last = { 1'b0, dec_i } == { size_m, 1'b0 } - 4'd1;
wire       dec_a_msb = size_m == SIZE_8 ? temp[7]   : size_m == SIZE_16 ? temp[15]   : temp[31];
wire       dec_b_msb = size_m == SIZE_8 ? source[7] : size_m == SIZE_16 ? source[15] : source[31];
wire       dec_r_msb = size_m == SIZE_8 ? result[7] : size_m == SIZE_16 ? result[15] : result[31];

// LDX, LDY, CPX and CPY with a memory operand
// read as many bytes as X is wide (65816), not M: LDY/CPY/CPX dp, abs and LDY
// dp,X, abs,X ($A4 $AC $B4 $BC $C4 $CC $E4 $EC), LDX dp, abs, dp,Y, abs,Y
// ($A6 $AE $B6 $BE). The immediate forms and STX/STY already used X.
wire index_mem_op = bbb[0] && ((cc == 2'b00 && (aaa == OP_LDY ||
                                 (!bbb[2] && (aaa == OP_CPY || aaa == OP_CPX)))) ||
                               (cc == 2'b10 && aaa == OP_LDX));

// Address of byte n of the operand at base.
// Direct-page, stack-relative and PEI operands are in bank 0 and wrap from
// $00FFFF to $000000 (W65C832 datasheet 3.5.10, 3.5.22); operand bytes of
// an instruction wrap inside the program bank (W65C832 datasheet 3.4):
// wrap = 1. Data-bank operands (abs, long, indexed and indirect results)
// carry into the next bank: wrap = 0. (The address used to be a 24-bit
// increment in every case.)
function [23:0] ea_byte(input [23:0] base, input [2:0] n, input wrap);
  reg [16:0] lo;
  begin
    lo = { 1'b0, base[15:0] } + { 14'd0, n };
    ea_byte = { base[23:16] + { 7'd0, lo[16] & ~wrap }, lo[15:0] };
  end
endfunction

// This block is the main CPU instruction execute state machine.
always @(posedge clk) begin
  if (!button_reset)
    state <= STATE_RESET;
  else if (!button_halt)
    state <= STATE_HALTED;
  else if (mem_bus_halted == 0)
    case (state)
      STATE_RESET:
        begin
          flags[FLAG_PENDING_INTERRUPT] <= 0;
          flags[FLAG_E16] <= 1;
          flags[FLAG_E8]  <= 1;
          flags[FLAG_N]   <= 0; // was never set (X until the first N write)
          flags[FLAG_V]   <= 0;
          flags[FLAG_M]   <= 1;
          flags[FLAG_X]   <= 1;
          flags[FLAG_D]   <= 0;
          flags[FLAG_I]   <= 0;
          flags[FLAG_C]   <= 0;
          flags[FLAG_Z]   <= 0;
          mem_address <= 0;
          mem_write_enable <= 0;
          mem_bus_enable <= 0;
          mem_bus_reset <= 1;
          delay_loop <= 12000;
          reg_a <= 0;
          reg_x <= 0;
          reg_y <= 0;
          dr <= 0;
          dbr <= 0;
          pbr <= 0;
          sp <= 16'h1ff;
          bank <= 0;
          state <= STATE_DELAY_LOOP;
        end
      STATE_DELAY_LOOP:
        begin
          // This is probably not needed. The chip starts up fine without it.
          if (delay_loop == 0) begin
            mem_bus_reset <= 0;

            // If button is not pushed, start rom.v code otherwise use Winbond
            // flash.
            if (button_program_select) begin
              pc <= 16'h4000;
            end else begin
              pc <= 16'hc000;
            end

            state <= STATE_FETCH_OP_0;
          end

          delay_loop <= delay_loop - 1;
        end
      STATE_FETCH_OP_0:
        begin
          source <= 0;
          indirect_count <= 0;
          indirect_total <= 1;
          absolute_count <= 0;
          immediate_count <= 0;
          push_count <= 0;
          pop_count <= 0;
          wb_count <= 0;
          ea <= 0;
          ea_indirect <= 0;
          ea_wrap <= 1; // PBR:PC operands, D, S, PEI; cleared for data-bank modes
          size_imm <= size_m;
          is_sub <= 0;
          dec_op <= 0;
          // While X = 1 (8-bit index registers) the X and Y high
          // bytes are 0, as on the 65816, whichever instruction set X: SEP,
          // PLP, RTI (and XCE). This core has 32-bit index registers,
          // so bits 31:8 are cleared, the same width rule as XCE. Done here,
          // at the start of the next instruction, so every path is covered;
          // nothing reads X or Y between the flag write and this state.
          if (size_x == SIZE_8) begin
            reg_x[31:8] <= 0;
            reg_y[31:8] <= 0;
          end
          affects_v <= 0;
          affects_c <= 0;
          affects_n <= 1;
          wb <= 1;
          wb_state <= STATE_WRITEBACK_A;
          long_branch <= 0;
          branch_offset <= 0;
          mem_address <= { pbr, pc };
          mem_bus_enable <= 1;
          state <= STATE_FETCH_OP_1;
        end
      STATE_FETCH_OP_1:
        begin
          mem_bus_enable <= 0;
          instruction <= mem_read;
          state <= STATE_DECODE;
          pc <= pc + 1;
        end
      STATE_DECODE:
        begin
          case (instruction[1:0])
            2'b00:
              if (aaa == OP_TSB && bbb[0] == 1) begin
                next_state <= STATE_TEST_BITS;
                state <= STATE_FETCH_ABSOLUTE_0;
              end else if (bbb == 3'b000 && aaa != OP_LDY && aaa != OP_CPY && aaa != OP_CPX) begin
                case (aaa)
                  // BRK is a software interrupt (was STATE_HALTED forever).
                  OP_BRK: begin_interrupt(16'hfffe, 16'hffe6, 16'hffd6);
                  OP_JSR:
                    begin
                      ea <= { pbr, pc };
                      pc <= pc + 2;
                      size_imm <= 2;
                      state <= STATE_FETCH_IMMEDIATE_0;
                      next_state <= STATE_EXECUTE_00_0;
                    end
                  OP_RTI:
                    begin
                      size_imm <= is_emulation_8 ? 3 : 4;
                      state <= STATE_RTI_0;
                    end
                  OP_RTS: begin size_imm <= 2; state <= STATE_POP_0; end
                  OP_BRA: state <= STATE_BRANCH_0;
                endcase
              end else if (bbb == 3'b010) begin
                if (aaa[2] == 0) begin
                  // PHP, PLP, PHA, PLA.
                  // PHP in emulation mode pushes bits 5 and 4 (B) as 1.
                  result   <= aaa[1] == 1 ? reg_a  : (is_emulation_8 ? flags[7:0] | 8'h30 : flags[7:0]);
                  size_imm <= aaa[1] == 1 ? size_m : SIZE_8;
                  state    <= aaa[0] == 0 ? STATE_PUSH_0 : STATE_POP_0;
                end else begin
                  case (aaa[1:0])
                    // DEY, TAY, INY, INX.
                    2'b00: result <= reg_y - 1;
                    2'b01: result <= reg_a;
                    2'b10: result <= reg_y + 1;
                    2'b11: result <= reg_x + 1;
                  endcase
                  state <= aaa[1:0] == 2'b11 ?
                    STATE_WRITEBACK_X : STATE_WRITEBACK_Y;
                end
              end else if (bbb == 3'b100) begin
                state <= STATE_BRANCH_0;
              end else if (bbb == 3'b001 && aaa == OP_STZ) begin
                // stz ZP
                size_imm <= size_m;
                next_state <= STATE_STZ;
                state <= STATE_FETCH_ABSOLUTE_0;
              end else if (bbb == 3'b001 && aaa == OP_MVP) begin
                state <= STATE_MOVE_BLOCK_0;
              end else if (bbb == 3'b011 && aaa == OP_JMP_ABS) begin
                state <= STATE_JMP_ABS_0;
              end else if (bbb == 3'b101) begin
                case (aaa)
                  OP_MVN: state <= STATE_MOVE_BLOCK_0;
                  OP_STZ:
                    begin
                      // stz ZP, x
                      size_imm <= size_m;
                      next_state <= STATE_STZ;
                      state <= STATE_FETCH_ABSOLUTE_0;
                    end
                  OP_PEI:
                    begin
                      size_imm <= 2;
                      next_state <= STATE_CALC_PER;
                      state <= STATE_CALC_PEI_0;
                    end
                  OP_PEA:
                    begin
                      ea <= { pbr, pc };
                      pc <= pc + 2;
                      size_imm <= 2;
                      next_state <= STATE_CALC_PER;
                      state <= STATE_FETCH_IMMEDIATE_0;
                    end
                  OP_LDY:
                    begin
                      // ldy addr, x (101)
                      next_state <= STATE_EXECUTE_00_0;
                      state <= STATE_FETCH_ABSOLUTE_0;
                    end
                  // BIT dp,X (0x34) and STY dp,X (0x94) had no next
                  // state (CPU hung in STATE_DECODE).
                  OP_BIT, OP_STY:
                    begin
                      next_state <= STATE_EXECUTE_00_0;
                      state <= STATE_FETCH_ABSOLUTE_0;
                    end
                endcase
              end else if (bbb == 3'b110) begin
                // CLC, SEC, CLI, SEI, TYA, CLV, CLD, SED.
                case (aaa[2:1])
                  2'b00: flags[FLAG_C] <= aaa[0];
                  2'b01: flags[FLAG_I] <= aaa[0];
                  2'b10:
                    if (aaa[0] == 0)
                      result <= reg_y;
                    else
                      flags[FLAG_V] <= 0;
                  2'b11: flags[FLAG_D] <= aaa[0];
                endcase

                state <= aaa == OP_TYA ? STATE_WRITEBACK_A : STATE_FETCH_OP_0;
              end else if (bbb == 3'b111) begin
                if (aaa == OP_JMPL) begin
                  ea <= { pbr, pc };
                  pc <= pc + 3;
                  size_imm <= 3;
                  next_state <= STATE_JUMP_LONG;
                  state <= STATE_FETCH_IMMEDIATE_0;
                end else if (aaa == OP_JMP_ABS_X) begin
                  state <= STATE_JMP_ABS_0;
                end else if (aaa == OP_JSR_ABS_X) begin
                  state <= STATE_JMP_ABS_0;
                end else if (aaa == OP_STZ_2) begin
                  // stz absolute;
                  size_imm <= size_m;
                  next_state <= STATE_STZ;
                  state <= STATE_FETCH_ABSOLUTE_0;
                end else if (aaa == OP_BIT || aaa == OP_LDY) begin
                  // BIT abs,X (0x3C) and LDY abs,X (0xBC) had no next
                  // state (CPU hung in STATE_DECODE).
                  next_state <= STATE_EXECUTE_00_0;
                  state <= STATE_FETCH_ABSOLUTE_0;
                end else if (aaa == 3'b110) begin
                  // JML [abs] (0xDC) had no next state (hung).
                  state <= STATE_JMP_ABS_0;
                end
              end else begin
                if (aaa == OP_JMP && bbb == 3'b011) begin
                  ea <= { pbr, pc };
                  pc <= pc + 2;
                  size_imm <= 2;
                  next_state <= STATE_EXECUTE_00_0;
                  state <= STATE_FETCH_IMMEDIATE_0;
                end else if (aaa == OP_JMP_IND && bbb == 3'b011) begin
                  size_imm <= 2;
                  next_state <= STATE_EXECUTE_00_0;
                  state <= STATE_FETCH_ABSOLUTE_0;
                end else begin
                  case (addressing_mode)
                    MODE_IMMEDIATE:
                      begin
                        ea <= { pbr, pc };

                        if (aaa == OP_BIT) begin
                          pc <= pc + size_m;
                        end else begin
                          pc <= pc + size_x;
                          size_imm <= size_x;
                        end

                        state <= STATE_FETCH_IMMEDIATE_0;
                      end
                    MODE_ABSOLUTE:   state <= STATE_FETCH_ABSOLUTE_0;
                    MODE_INDIRECT_X: state <= STATE_FETCH_INDIRECT_0;
                    MODE_INDIRECT_Y: state <= STATE_FETCH_INDIRECT_0;
                    MODE_ABSOLUTE_X: state <= STATE_FETCH_ABSOLUTE_0;
                    MODE_ABSOLUTE_Y: state <= STATE_FETCH_ABSOLUTE_0;
                    default:         state <= STATE_HALTED;
                  endcase

                  next_state <= STATE_EXECUTE_00_0;
                end
              end
            2'b01:
              begin
                case (addressing_mode)
                  MODE_IMMEDIATE:
                    begin
                      ea <= { pbr, pc };
                      pc <= pc + size_m;
                      state <= STATE_FETCH_IMMEDIATE_0;
                    end
                  MODE_ABSOLUTE:   state <= STATE_FETCH_ABSOLUTE_0;
                  MODE_INDIRECT_X: state <= STATE_FETCH_INDIRECT_0;
                  MODE_INDIRECT_Y: state <= STATE_FETCH_INDIRECT_0;
                  MODE_ABSOLUTE_X: state <= STATE_FETCH_ABSOLUTE_0;
                  MODE_ABSOLUTE_Y: state <= STATE_FETCH_ABSOLUTE_0;
                  default:         state <= STATE_ERROR;
                endcase

                next_state <= STATE_EXECUTE_01_0;
              end
            2'b10:
              begin
                if (bbb == 3'b000 && aaa != 3'b101 ||
                    instruction[7:2] == 6'b100_000) begin
                  //  bbb == imm    aaa != ldx    or  instruction == stx #
                  // stx 100_000_10
                  // ldx 101_000_10
                  // stx 0x100  8e  100 011 10
                  // ldx #5     a2  101 000 10
                  case (aaa)
                    // COP is a software interrupt (was STATE_ERROR).
                    OP_COP: begin_interrupt(16'hfff4, 16'hffe4, 16'hffd4);
                    OP_JSL:
                      begin
                        ea <= { pbr, pc };
                        pc <= pc + 3;
                        size_imm <= 3;
                        next_state <= STATE_JUMP_LONG;
                        state <= STATE_FETCH_IMMEDIATE_0;
                      end
                    // WDM is a 2-byte NOP (was STATE_ERROR).
                    OP_WDM: begin pc <= pc + 1; state <= STATE_FETCH_OP_0; end
                    OP_PER:
                      begin
                        ea <= { pbr, pc };
                        pc <= pc + 2;
                        size_imm <= 2;
                        next_state <= STATE_CALC_PER;
                        state <= STATE_FETCH_IMMEDIATE_0;
                      end
                    OP_BRL: begin state <= STATE_BRANCH_0; long_branch = 1; end
                    OP_REP: state <= STATE_SET_FLAGS_0;
                    OP_SEP: state <= STATE_SET_FLAGS_0;
                  endcase
                end else if (bbb == 3'b010 && aaa[2] == 1) begin
                  // bbb == accumulator and aaa == (stx, ldx, dec, inc).
                  case (aaa)
                    OP_TXA: begin result <= reg_x; state <= STATE_WRITEBACK_A; end
                    OP_TAX: begin result <= reg_a; state <= STATE_WRITEBACK_X; end
                    OP_DEX: begin result <= reg_x - 1; state <= STATE_WRITEBACK_X; end
                    OP_NOP: state <= STATE_FETCH_OP_0;
                  endcase
                end else if (bbb == 3'b110) begin
                  case (aaa)
                    OP_INC_A:
                      begin
                        result <= reg_a + 1;
                        state  <= STATE_WRITEBACK_A;
                      end
                    OP_DEC_A:
                      begin
                        result <= reg_a - 1;
                        state  <= STATE_WRITEBACK_A;
                      end
                    OP_TXS:
                      begin
                        // 65816 rules. Emulation: S = $01xx.
                        // Native with 8-bit X: S = $00xx (the old S high
                        // byte used to be kept). 16/32-bit X: S = X[15:0]
                        // (S is 16 bits in this core).
                        if (is_emulation_8)
                          sp <= { 8'h01, reg_x[7:0] };
                        else if (size_x == SIZE_8)
                          sp <= { 8'h00, reg_x[7:0] };
                        else
                          sp <= reg_x[15:0];

                        state <= STATE_FETCH_OP_0;
                      end
                    OP_TSX: begin result <= sp; state <= STATE_WRITEBACK_X; end
                    OP_PHY: state <= STATE_PUSH_0;
                    OP_PLY: state <= STATE_POP_0;
                    OP_PHX: state <= STATE_PUSH_0;
                    OP_PLX: state <= STATE_POP_0;
                    default: state <= STATE_ERROR;
                  endcase

                  if (aaa[1:0] == 2'b10)
                    result <= aaa[2] == 0 ? reg_y : reg_x;

                  size_imm <= size_x;
                end else if (bbb == 3'b111) begin
                  // bbb == absolute, X.
                  if (aaa == OP_STZ_2) begin
                    // stz absolute, x
                    size_imm <= size_m;
                    next_state <= STATE_STZ;
                    state <= STATE_FETCH_ABSOLUTE_0;
                  end else begin
                    // ASL/ROL/LSR/ROR/DEC/INC abs,X and LDX abs,Y
                    // (0x1E/3E/5E/7E/DE/FE/BE; was STATE_ERROR).
                    next_state <= STATE_EXECUTE_10_0;
                    state <= STATE_FETCH_ABSOLUTE_0;
                  end
                end else if (bbb == 3'b100) begin
                  // bbb == Indirect addressing mode (dp).
                  state <= STATE_FETCH_INDIRECT_0;
                  next_state <= STATE_EXECUTE_01_0;
                end else begin
                  case (addressing_mode)
                    MODE_IMMEDIATE:
                      begin
                        ea <= { pbr, pc };

                        // Only LDX or STX should be able to end up in
                        // here.
                        //if (aaa == OP_LDX || aaa == OP_STX) begin
                          pc <= pc + size_x;
                          size_imm <= size_x;
                        //end else begin
                        //  pc <= pc + size_m;
                        //end

                        state <= STATE_FETCH_IMMEDIATE_0;
                      end
                    MODE_ABSOLUTE:   state <= STATE_FETCH_ABSOLUTE_0;
                    MODE_ABSOLUTE_X: state <= STATE_FETCH_ABSOLUTE_0;
                    MODE_ABSOLUTE_Y: state <= STATE_FETCH_ABSOLUTE_0; // STX/LDX dp,Y
                    MODE_A:
                      begin
                        source <= reg_a;
                        state <= STATE_EXECUTE_10_0;
                      end
                    default:         state <= STATE_ERROR;
                  endcase

                  next_state <= STATE_EXECUTE_10_0;
                end
              end
            2'b11:
              case (bbb)
                3'b010:
                  begin
                    case (aaa)
                      OP_PHD: begin state <= STATE_PUSH_0; result <= dr; end
                      OP_PLD: state <= STATE_POP_0;
                      OP_PHK: begin state <= STATE_PUSH_0; result <= pbr; end
                      OP_RTL: state <= STATE_POP_0;
                      OP_PHB:
                        begin state <= STATE_PUSH_0; result <= dbr; end
                      OP_PLB: state <= STATE_POP_0;
                      OP_WAI:
                        if (flag_pending_interrupt == 1) state <= STATE_FETCH_OP_0;
                      OP_XBA:
                        begin
                          reg_a[7:0]  <= reg_a[15:8];
                          reg_a[15:8] <= reg_a[7:0];
                          // N/Z from the new low byte (old B), not the old A.
                          flags[FLAG_Z] <= reg_a[15:8] == 0;
                          flags[FLAG_N] <= reg_a[15];
                          state <= STATE_FETCH_OP_0;
                        end
                    endcase

                    // PHD/PLD move 2 bytes, PHK/PHB/PLB 1 byte (these were
                    // swapped: PHD pushed 1 byte, PHK/PHB/PLB 2).
                    if (aaa == OP_RTL)
                      size_imm <= 3;
                    else
                      size_imm <= (aaa == OP_PHD || aaa == OP_PLD) ? 2 : 1;
                  end
                3'b110:
                  begin
                    case (aaa)
                      // TCS/TCD always move 16 bits (65816), in emulation
                      // S stays in page 1. They used to move only 8 bits when M = 1.
                      OP_TCS:
                        sp[15:0] <= is_emulation_8 ? { 8'h01, reg_a[7:0] } : reg_a[15:0];
                      // TSC/TDC always move all 16 bits of S/D into
                      // the accumulator and set N/Z from that 16-bit value
                      // (65816). With an 8 or 16-bit A the 16-bit "C" =
                      // A[15:0] is written (A[31:16] kept, as for every other
                      // 8/16-bit A write in this core); with a 32-bit A the
                      // value is zero-extended to 32 bits. They used to write only
                      // size_m bits (8 when M = 1) through WRITEBACK_A.
                      OP_TSC:
                        begin
                          if (size_m == SIZE_32)
                            reg_a <= { 16'h0000, sp };
                          else
                            reg_a[15:0] <= sp;
                          set_nz({ 16'h0000, sp }, SIZE_16);
                        end
                      OP_TCD:
                        begin
                          dr[15:0] <= reg_a[15:0];
                          set_nz(reg_a, SIZE_16); // TCD sets N/Z (16-bit)
                        end
                      OP_TDC:
                        begin
                          if (size_m == SIZE_32)
                            reg_a <= { 16'h0000, dr };
                          else
                            reg_a[15:0] <= dr;
                          set_nz({ 16'h0000, dr }, SIZE_16);
                        end
                      OP_TXY:
                        result <= reg_x;
                      OP_TYX:
                        result <= reg_y;
                      OP_STP:
                        // FIXME: Stop clock?
                        state <= STATE_HALTED;
                      OP_XCE:
                        begin
                          flags[FLAG_C]  <= flag_e8;
                          flags[FLAG_E8] <= flag_c;

                          // FIXME: This is XFE in 32 bit mode?
                          if (! is_emulation_8) begin
                            flags[FLAG_V]   <= flag_e16;
                            flags[FLAG_E16] <= flag_v;
                          end

                          // When this XCE leaves the CPU in emulation
                          // mode (new E8 = C, new E16 = V, or E16 kept when
                          // already in emulation) apply the 65816 rules: M = X
                          // = 1, S high byte = 0x01, X and Y high bytes = 0
                          // (bits 31:8 in this 32-bit core). A (and B) and D
                          // are kept. XCE used to only swap the flags.
                          if (flag_c && (is_emulation_8 || flag_v)) begin
                            flags[FLAG_M] <= 1;
                            flags[FLAG_X] <= 1;
                            sp[15:8] <= 8'h01;
                            reg_x[31:8] <= 0;
                            reg_y[31:8] <= 0;
                          end
                        end
                    endcase

                    if (aaa == OP_STP)
                      state <= STATE_HALTED; // was overridden by FETCH_OP_0 below (STP was a NOP)
                    else if (aaa == OP_TYX)
                      state <= STATE_WRITEBACK_X;
                    else if (aaa == OP_TXY)
                      state <= STATE_WRITEBACK_Y;
                    else
                      state <= STATE_FETCH_OP_0;
                  end
                default:
                  begin
                    case (addressing_mode)
                      MODE_STACK_RELATIVE: state <= STATE_FETCH_ABSOLUTE_0;
                      MODE_ABSOLUTE:       state <= STATE_FETCH_ABSOLUTE_0;
                      MODE_INDIRECT_S_Y:   state <= STATE_FETCH_INDIRECT_0;
                      MODE_ABSOLUTE_X:     state <= STATE_FETCH_ABSOLUTE_0;
                      MODE_INDIRECT_24:
                        begin
                          state <= STATE_FETCH_INDIRECT_0;
                          indirect_total <= 2;
                        end
                      MODE_INDIRECT_24_Y:
                        begin
                          state <= STATE_FETCH_INDIRECT_0;
                          indirect_total <= 2;
                        end
                      default:             state <= STATE_ERROR;
                    endcase

                    //state <= STATE_ERROR;
                    next_state <= STATE_EXECUTE_01_0;
                  end
            endcase
          endcase

          // Memory operand of LDX/LDY/CPX/CPY at the X width.
          if (index_mem_op) size_imm <= size_x;
        end
      STATE_FETCH_INDIRECT_0:
        begin
          ea_wrap <= 0; // the data of every indirect mode is a data-bank address
          mem_address <= { pbr, pc };
          mem_bus_enable <= 1;
          pc <= pc + 1;
          state <= STATE_FETCH_INDIRECT_1;
        end
      STATE_FETCH_INDIRECT_1:
        begin
          mem_bus_enable <= 0;

          // (dp,X) adds X. The X term used to be overridden by
          // the "else" below, so (dp,X) behaved as (dp). In emulation mode
          // with DL = 0, dp + X wraps within the direct page (6502 zp wrap).
          if (addressing_mode == MODE_INDIRECT_X) begin
            if (is_emulation_8 && dr[7:0] == 0)
              ea_indirect <= { dr[15:8], mem_read + reg_x[7:0] };
            else
              case (size_x)
                SIZE_8:  ea_indirect <= mem_read + dr + reg_x[7:0];
                default: ea_indirect <= mem_read + dr + reg_x[15:0];
              endcase
          end else if (addressing_mode == MODE_INDIRECT_S_Y)
            ea_indirect <= mem_read + sp;
          else
            ea_indirect[15:0] <= mem_read + dr;

          state <= STATE_FETCH_INDIRECT_2;
        end
      STATE_FETCH_INDIRECT_2:
        begin
          // The data bank is DBR in every mode, emulation included
          // (65816: PLB works there too); it used to be bank 0 in emulation.
          ea[23:16] <= dbr;

          // The pointer of (dp), (dp,X), (dp),Y, [dp], [dp],Y and
          // (sr,S),Y is a direct-page or stack address, so it is read from
          // bank 0 (65816, like the direct page); the data bank (DBR, or the
          // third pointer byte for [dp]) only applies to the data. The
          // pointer used to be read from {DBR, ea_indirect}.
          mem_address <= { 8'h00, ea_indirect };
          // in emulation mode with DL = 0 the 16-bit pointer of (dp),
          // (dp,X) and (dp),Y wraps within the direct page (6502: ($FF),Y
          // takes its high byte from $00).
          if (is_emulation_8 && dr[7:0] == 0 && indirect_total == 1 &&
              addressing_mode != MODE_INDIRECT_S_Y)
            ea_indirect <= { ea_indirect[15:8], ea_indirect[7:0] + 8'd1 };
          else
            ea_indirect <= ea_indirect + 1;
          mem_bus_enable <= 1;
          state <= STATE_FETCH_INDIRECT_3;
        end
      STATE_FETCH_INDIRECT_3:
        begin
          mem_bus_enable <= 0;
          indirect_count <= indirect_count + 1;

          case (indirect_count)
            0: ea[7:0]    <= mem_read;
            1: ea[15:8]   <= mem_read;
            2: ea[23:16] <= mem_read;
          endcase

          if (indirect_count == indirect_total) begin
            if (addressing_mode == MODE_INDIRECT_X ||
                addressing_mode == MODE_INDIRECT)
              state <= STATE_FETCH_IMMEDIATE_0;
            else
              state <= STATE_FETCH_INDIRECT_Y;
          end else begin
            state <= STATE_FETCH_INDIRECT_2;
          end
        end
      STATE_FETCH_INDIRECT_Y:
        begin
          case (size_x)
            SIZE_8:  ea <= ea + reg_y[7:0];
            SIZE_16: ea <= ea + reg_y[15:0];
            SIZE_32: ea <= ea + reg_y[31:0];
          endcase

          state <= STATE_FETCH_IMMEDIATE_0;
        end
      STATE_FETCH_ABSOLUTE_0:
        begin
          // MODE_ZP and MODE_ABSOLUTE are the same, the difference is
          // extra_bytes.
          // abs,X and abs,Y (MODE_ABSOLUTE_X/Y with 2 operand
          // bytes) also address DBR:abs + index in native mode; they used
          // bank 0. The direct-page forms (dp,X, dp,Y) get
          // bank 0 in STATE_FETCH_INDEXED, and the long forms (3 operand
          // bytes) replace the bank with their third byte.
          // In emulation mode as well (was native mode only).
          if ((addressing_mode == MODE_ZP || addressing_mode == MODE_ABSOLUTE_X ||
               addressing_mode == MODE_ABSOLUTE_Y) &&
              absolute_count != 1) begin
            ea[23:16] <= dbr;
          end

          mem_address <= { pbr, pc };
          mem_bus_enable <= 1;
          pc <= pc + 1;
          absolute_count <= absolute_count + 1;

          state <= STATE_FETCH_ABSOLUTE_1;
        end
      STATE_FETCH_ABSOLUTE_1:
        begin
          mem_bus_enable <= 0;
          // One operand byte = dp, dp,X, dp,Y or sr,S (bank 0, wraps);
          // two or three = abs, abs,X, abs,Y, long, long,X (carry).
          ea_wrap <= extra_bytes == 1;

          case (absolute_count)
            1: ea[7:0]   <= mem_read;
            2: ea[15:8]  <= mem_read;
            3: ea[23:16] <= mem_read;
          endcase

          if (absolute_count == extra_bytes)
            if (addressing_mode == MODE_ZP && extra_bytes == 1) begin
              state <= STATE_FETCH_DIRECT_PAGE;
            end else if (addressing_mode == MODE_ABSOLUTE) begin
              state <= STATE_FETCH_IMMEDIATE_0;
            end else if (addressing_mode == MODE_STACK_RELATIVE) begin
              state <= STATE_FETCH_STACK_INDEXED;
            end else begin
              offset <= addressing_mode == MODE_ABSOLUTE_X ? reg_x : reg_y;
              state <= STATE_FETCH_INDEXED;
            end
          else
            state <= STATE_FETCH_ABSOLUTE_0;
        end
      STATE_FETCH_DIRECT_PAGE:
        begin
          // direct page is D + offset in bank 0, in every mode
          // (D used to be ignored in emulation mode, bank = DBR in native mode).
          ea <= { 8'h00, dr + { 8'h00, ea[7:0] } };
          state <= STATE_FETCH_IMMEDIATE_0;
        end
      STATE_FETCH_STACK_INDEXED:
        begin
          // S + sr is a 16-bit sum in bank 0 (W65C832 datasheet 3.5.22);
          // the 24-bit ea + sp carried into bank 1.
          ea <= { 8'h00, sp + { 8'h00, ea[7:0] } };
          state <= STATE_FETCH_IMMEDIATE_0;
        end
      STATE_FETCH_INDEXED:
        begin
          if (extra_bytes == 1) begin
            // dp,X / dp,Y: D + offset + index in bank 0. In emulation
            // mode with DL = 0 the index wraps within the direct page, as
            // zp,X/zp,Y wrap in zero page on the 6502. (D was not added and
            // the index did not wrap.)
            if (is_emulation_8 && dr[7:0] == 0)
              ea <= { 8'h00, dr[15:8], ea[7:0] + offset[7:0] };
            else
              case (size_x)
                SIZE_8:  ea <= { 8'h00, dr + { 8'h00, ea[7:0] } + { 8'h00, offset[7:0] } };
                default: ea <= { 8'h00, dr + { 8'h00, ea[7:0] } + offset[15:0] };
              endcase
          end else
          case (size_x)
            SIZE_8:  ea <= ea + offset[7:0];
            SIZE_16: ea <= ea + offset[15:0];
            SIZE_32: ea <= ea + offset[31:0];
          endcase

          state <= STATE_FETCH_IMMEDIATE_0;
        end
      STATE_FETCH_IMMEDIATE_0:
        begin
          mem_address <= ea_byte(ea, immediate_count, ea_wrap); // was ea + immediate_count
          mem_bus_enable <= 1;
          immediate_count <= immediate_count + 1;
          state <= STATE_FETCH_IMMEDIATE_1;
        end
      STATE_FETCH_IMMEDIATE_1:
        begin
          mem_bus_enable <= 0;

          case (immediate_count[1:0])
            1: source[7:0]   <= mem_read;
            2: source[15:8]  <= mem_read;
            3: source[23:16] <= mem_read;
            0: source[31:24] <= mem_read;
          endcase

          if (immediate_count == size_imm)
            state <= next_state;
          else
            state <= STATE_FETCH_IMMEDIATE_0;
        end
      STATE_EXECUTE_00_0:
        begin
          if (aaa == OP_JMP || aaa == OP_JMP_IND || (aaa == OP_JSR && bbb == 3'b000)) begin
            pc[15:0] <= source;
          end else if (aaa == OP_BIT) begin
            case (size_m)
              SIZE_8:  temp <= { 24'b0, reg_a[7:0]  };
              SIZE_16: temp <= { 16'b0, reg_a[15:0] };
              SIZE_32: temp <= {        reg_a[31:0] };
            endcase

            wb <= 0;
            affects_n <= 0;
            // N, V = top two bits of the operand for 16/32-bit M.
            case (size_m)
              SIZE_8:  begin flags[FLAG_N] <= source[7];  flags[FLAG_V] <= source[6];  end
              SIZE_16: begin flags[FLAG_N] <= source[15]; flags[FLAG_V] <= source[14]; end
              default: begin flags[FLAG_N] <= source[31]; flags[FLAG_V] <= source[30]; end
            endcase
          end else if (aaa == OP_CPY || aaa == OP_LDY || aaa == OP_STY) begin
            case (size_x)
              SIZE_8:  temp <= { 24'b0, reg_y[7:0]  };
              SIZE_16: temp <= { 16'b0, reg_y[15:0] };
              SIZE_32: temp <= {        reg_y[31:0] };
            endcase

            wb_state <= STATE_WRITEBACK_Y;
          end else if (aaa == OP_CPX) begin
            case (size_x)
              SIZE_8:  temp <= { 24'b0, reg_x[7:0]  };
              SIZE_16: temp <= { 16'b0, reg_x[15:0] };
              SIZE_32: temp <= {        reg_x[31:0] };
            endcase

            wb_state <= STATE_WRITEBACK_X;
          end

          if (aaa == OP_JMP || aaa == OP_JMP_IND) begin
            state <= STATE_FETCH_OP_0;
          end else if (aaa == OP_JSR && bbb == 3'b000) begin
            result <= pc[15:0] - 16'd1; // JSR pushes the address of its last byte
            state <= STATE_PUSH_0;
          end else begin
            state <= STATE_EXECUTE_00_1;
          end
        end
      STATE_EXECUTE_00_1:
        begin
          case (aaa)
            OP_BIT: begin result <= temp & source; wb <= 0; end
            //OP_JMP: result <= temp & source;
            //OP_JMP_IND: result <= temp ^ source;
            OP_STY: result <= temp;
            OP_LDY: result <= source;
            OP_CPY: begin result <= temp - source; wb <= 0; affects_c <= 1; is_sub <= 1; end // is_sub
            OP_CPX: begin result <= temp - source; wb <= 0; affects_c <= 1; is_sub <= 1; end // is_sub
          endcase

          if (aaa == OP_STY) begin
            size_imm <= size_x;
            state <= STATE_WRITEBACK_MEM_0;
          end else begin
            state <= wb_state;
          end
        end
      STATE_EXECUTE_01_0:
        begin
          case (size_m)
            SIZE_8:  temp <= { 24'b0, reg_a[7:0]  };
            SIZE_16: temp <= { 16'b0, reg_a[15:0] };
            SIZE_32: temp <= {        reg_a[31:0] };
          endcase

          state <= STATE_EXECUTE_01_1;
        end
      STATE_EXECUTE_01_1:
        begin
          case (aaa)
            OP_ORA: result <= temp | source;
            OP_AND: result <= temp & source;
            OP_EOR: result <= temp ^ source;
            OP_ADC:
              begin
                // Decimal mode (D was ignored): STATE_DECIMAL below.
                result <= temp + source + flag_c;
                dec_op <= flag_d;
                dec_cy <= flag_c;
                affects_c <= 1;
                affects_v <= 1;
              end
            OP_STA:
              if (bbb == 3'b010) begin
                // OP_BIT_IMM: bit #imm
                // BIT #imm changes only Z (65C02/65816); it used to also
                // copy bits 7/6 into N/V.
                affects_n <= 0;
                wb <= 0;
                result <= temp & source;
              end else begin
                result <= temp;
              end
            OP_LDA: result <= source;
            OP_CMP:
              begin
                result <= temp - source;
                wb <= 0;
                is_sub <= 1;
                affects_c <= 1;
              end
            OP_SBC:
              begin
                // Decimal mode (D was ignored): STATE_DECIMAL below.
                result <= temp - source - 1 + flag_c;
                dec_op <= flag_d;
                dec_cy <= ~flag_c;
                is_sub <= 1;
                affects_c <= 1;
                affects_v <= 1;
              end
          endcase

          // wb_state should always be STATE_WRITEBACK_A.
          dec_i <= 0;
          if (aaa == OP_STA && bbb != 3'b010)
            state <= STATE_WRITEBACK_MEM_0;
          else if (flag_d && (aaa == OP_ADC || aaa == OP_SBC))
            state <= STATE_DECIMAL;
          else
            state <= wb_state;
        end
      STATE_DECIMAL:
        begin
          // one BCD digit of a decimal ADC/SBC (see dec_* above). The
          // first step still sees the binary result: SBC takes V from it.
          if (dec_i == 0) begin
            result <= 0;
            if (dec_sub) dec_v <= (dec_a_msb != dec_b_msb) && (dec_r_msb != dec_a_msb);
          end
          result[{ dec_i, 2'b00 } +: 4] <= dec_r_d;
          dec_cy <= dec_adj;
          if (dec_last) begin
            dec_c <= dec_sub ? ~dec_adj : dec_adj;
            if (!dec_sub) dec_v <= (dec_a_msb == dec_b_msb) && (dec_t[3] != dec_a_msb);
            state <= wb_state;
          end else begin
            dec_i <= dec_i + 3'd1;
          end
        end
      STATE_EXECUTE_10_0:
        begin
          if (aaa == OP_STX || aaa == OP_LDX) begin
            case (size_x)
              SIZE_8:  temp <= { 24'b0, reg_x[7:0]  };
              SIZE_16: temp <= { 16'b0, reg_x[15:0] };
              SIZE_32: temp <= {        reg_x[31:0] };
            endcase

            wb_state <= STATE_WRITEBACK_X;
          end else begin
            case (size_m)
              SIZE_8:  temp <= { 24'b0, reg_a[7:0]  };
              SIZE_16: temp <= { 16'b0, reg_a[15:0] };
              SIZE_32: temp <= {        reg_a[31:0] };
            endcase
          end

          state <= STATE_EXECUTE_10_1;
        end
      STATE_EXECUTE_10_1:
        begin
          case (aaa)
            OP_ASL:
              case (size_m)
                SIZE_8:  result[8:0]  <= { source[7],  source[6:0],  1'b0 };
                SIZE_16: result[16:0] <= { source[15], source[14:0], 1'b0 };
                SIZE_32: result[32:0] <= { source[31], source[30:0], 1'b0 };
              endcase
            OP_ROL:
              case (size_m)
                SIZE_8:  result[8:0]  <= { source[7],  source[6:0],  flag_c };
                SIZE_16: result[16:0] <= { source[15], source[14:0], flag_c };
                SIZE_32: result[32:0] <= { source[31], source[30:0], flag_c };
              endcase
            OP_LSR:
              case (size_m)
                SIZE_8:  result[8:0]  <= { source[0], 1'b0, source[7:1]  };
                SIZE_16: result[16:0] <= { source[0], 1'b0, source[15:1] };
                SIZE_32: result[32:0] <= { source[0], 1'b0, source[31:1] };
              endcase
            OP_ROR:
              case (size_m)
                SIZE_8:  result[8:0]  <= { source[0], flag_c, source[7:1]  };
                SIZE_16: result[16:0] <= { source[0], flag_c, source[15:1] };
                SIZE_32: result[32:0] <= { source[0], flag_c, source[31:1] };
              endcase
            OP_STX: result <= temp;
            OP_LDX: result <= source;
            OP_DEC: result <= source - 1;
            OP_INC: result <= source + 1;
          endcase

          // For ASL, ROL, LSR, ROR - the C flag is affected.
          if (aaa[2] == 0) affects_c <= 1;

          if (aaa == OP_STX) begin
            size_imm <= size_x;
            state <= STATE_WRITEBACK_MEM_0;
          end else if (aaa == OP_LDX) begin
            state <= STATE_WRITEBACK_X;
          end else begin
            state <= addressing_mode == MODE_A ?
              STATE_WRITEBACK_A : STATE_WRITEBACK_MEM_P;
          end
        end
      STATE_WRITEBACK_A:
        begin
          case (size_m)
            SIZE_8:
              begin
                if (wb == 1) reg_a[7:0] <= result[7:0];
                if (affects_c) flags[FLAG_C] <= result[8] ^ is_sub; // 6502 carry (C = no borrow) after CMP/SBC
                flags[FLAG_Z] <= result[7:0] == 0;
                if (affects_n) flags[FLAG_N] <= result[7];
                if (affects_v) flags[FLAG_V] <= temp[7] == (source[7] ^ is_sub) && result[7] != temp[7];
              end
            SIZE_16:
              begin
                if (wb == 1) reg_a[15:0] <= result[15:0];
                if (affects_c) flags[FLAG_C] <= result[16] ^ is_sub; // 6502 carry (C = no borrow) after CMP/SBC
                flags[FLAG_Z] <= result[15:0] == 0;
                if (affects_n) flags[FLAG_N] <= result[15];
                if (affects_v) flags[FLAG_V] <= temp[15] == (source[15] ^ is_sub) && result[15] != temp[15];
              end
            SIZE_32:
              begin
                if (wb == 1) reg_a[31:0] <= result[31:0];
                if (affects_c) flags[FLAG_C] <= result[32] ^ is_sub; // 6502 carry (C = no borrow) after CMP/SBC
                flags[FLAG_Z] <= result[31:0] == 0;
                if (affects_n) flags[FLAG_N] <= result[31];
                if (affects_v) flags[FLAG_V] <= temp[31] == (source[31] ^ is_sub) && result[31] != temp[31];
              end
          endcase

          // decimal ADC/SBC: C and V from the BCD unit.
          if (dec_op) begin
            flags[FLAG_C] <= dec_c;
            flags[FLAG_V] <= dec_v;
          end

          state <= STATE_FETCH_OP_0;
        end
      STATE_WRITEBACK_X:
        begin
          case (size_x)
            SIZE_8:
              begin
                if (wb == 1) reg_x[7:0] <= result[7:0];
                if (affects_c) flags[FLAG_C] <= result[8] ^ is_sub; // CPX/CPY set C
                flags[FLAG_Z] <= result[7:0] == 0;
                flags[FLAG_N] <= result[7];
              end
            SIZE_16:
              begin
                if (wb == 1) reg_x[15:0] <= result[15:0];
                if (affects_c) flags[FLAG_C] <= result[16] ^ is_sub; // CPX/CPY set C
                flags[FLAG_Z] <= result[15:0] == 0;
                flags[FLAG_N] <= result[15];
              end
            SIZE_32:
              begin
                if (wb == 1) reg_x[31:0] <= result[31:0];
                if (affects_c) flags[FLAG_C] <= result[32] ^ is_sub; // CPX/CPY set C
                flags[FLAG_Z] <= result[31:0] == 0;
                flags[FLAG_N] <= result[31];
              end
          endcase

          state <= STATE_FETCH_OP_0;
        end
      STATE_WRITEBACK_Y:
        begin
          case (size_x)
            SIZE_8:
              begin
                if (wb == 1) reg_y[7:0] <= result[7:0];
                if (affects_c) flags[FLAG_C] <= result[8] ^ is_sub; // CPX/CPY set C
                flags[FLAG_Z] <= result[7:0] == 0;
                flags[FLAG_N] <= result[7];
              end
            SIZE_16:
              begin
                if (wb == 1) reg_y[15:0] <= result[15:0];
                if (affects_c) flags[FLAG_C] <= result[16] ^ is_sub; // CPX/CPY set C
                flags[FLAG_Z] <= result[15:0] == 0;
                flags[FLAG_N] <= result[15];
              end
            SIZE_32:
              begin
                if (wb == 1) reg_y[31:0] <= result[31:0];
                if (affects_c) flags[FLAG_C] <= result[32] ^ is_sub; // CPX/CPY set C
                flags[FLAG_Z] <= result[31:0] == 0;
                flags[FLAG_N] <= result[31];
              end
          endcase

          state <= STATE_FETCH_OP_0;
        end
      STATE_WRITEBACK_MEM_P:
        begin
          case (size_m)
            SIZE_8:
              begin
                if (affects_c) flags[FLAG_C] <= result[8] ^ is_sub; // 6502 carry (C = no borrow) after CMP/SBC
                flags[FLAG_Z] <= result[7:0] == 0;
                flags[FLAG_N] <= result[7];
                if (affects_v) flags[FLAG_V] <= temp[7] == (source[7] ^ is_sub) && result[7] != temp[7];
              end
            SIZE_16:
              begin
                if (affects_c) flags[FLAG_C] <= result[16] ^ is_sub; // 6502 carry (C = no borrow) after CMP/SBC
                flags[FLAG_Z] <= result[15:0] == 0;
                flags[FLAG_N] <= result[15];
                if (affects_v) flags[FLAG_V] <= temp[15] == (source[15] ^ is_sub) && result[15] != temp[15];
              end
            SIZE_32:
              begin
                if (affects_c) flags[FLAG_C] <= result[32] ^ is_sub; // 6502 carry (C = no borrow) after CMP/SBC
                flags[FLAG_Z] <= result[31:0] == 0;
                flags[FLAG_N] <= result[31];
                if (affects_v) flags[FLAG_V] <= temp[31] == (source[31] ^ is_sub) && result[31] != temp[31];
              end
          endcase

          state <= STATE_WRITEBACK_MEM_0;
        end
      STATE_WRITEBACK_MEM_0:
        begin
          mem_bus_enable <= 1;
          mem_write_enable <= 1;
          mem_address <= ea_byte(ea, wb_count, ea_wrap); // was ea + wb_count

          case (wb_count)
            0: mem_write <= result[7:0];
            1: mem_write <= result[15:8];
            2: mem_write <= result[23:16];
            3: mem_write <= result[31:24];
          endcase

          wb_count <= wb_count + 1;

          state <= STATE_WRITEBACK_MEM_1;
        end
      STATE_WRITEBACK_MEM_1:
        begin
          mem_bus_enable <= 0;
          mem_write_enable <= 0;

          if (wb_count == size_imm)
            state <= STATE_FETCH_OP_0;
          else
            state <= STATE_WRITEBACK_MEM_0;
        end
      STATE_BRANCH_0:
        begin
          if (bbb == 3'b000)
            // OP_BRA, OP_BRL.
            do_branch <= 1;
          else
            // BPL, BMI, BVC, BVS, BCC, BCS, BNE, BEQ.
            case (aaa[2:1])
              2'b00: do_branch <= flag_n == aaa[0];
              2'b01: do_branch <= flag_v == aaa[0];
              2'b10: do_branch <= flag_c == aaa[0];
              2'b11: do_branch <= flag_z == aaa[0];
            endcase

          pc <= pc + 1;
          mem_address <= { pbr, pc };
          mem_bus_enable <= 1;
          state <= STATE_BRANCH_1;
        end
      STATE_BRANCH_1:
        begin
          mem_bus_enable <= 0;
          immediate_count <= immediate_count + 1;

          if (long_branch == 0) begin
            if (do_branch) pc[15:0] <= $signed(pc[15:0]) + $signed(mem_read);
            state <= STATE_FETCH_OP_0;
          end else begin
            if (immediate_count == 0) begin
              branch_offset <= mem_read;
              state <= STATE_BRANCH_0;
            end else begin
              if (do_branch) pc[15:0] <= pc[15:0] + { mem_read, branch_offset };
              state <= STATE_FETCH_OP_0;
            end
          end
        end
      STATE_SET_FLAGS_0:
        begin
          mem_address <= { pbr, pc };
          mem_bus_enable <= 1;
          pc <= pc + 1;
          state <= STATE_SET_FLAGS_1;
        end
      STATE_SET_FLAGS_1:
        begin
          case (aaa)
            // in emulation mode M and X (bits 5, 4) cannot be cleared.
            OP_REP: flags[7:0] <= (flags[7:0] & ~mem_read) | (is_emulation_8 ? 8'h30 : 8'h00);
            OP_SEP: flags[7:0] <= flags[7:0] | mem_read;
          endcase

          mem_bus_enable <= 0;
          state <= STATE_FETCH_OP_0;
        end
      STATE_PUSH_0:
        begin
          push_count <= size_imm;
          state <= STATE_PUSH_1;
        end
      STATE_PUSH_1:
        begin
          mem_bus_enable <= 1;
          mem_write_enable <= 1;
          mem_address <= sp;

          case (push_count)
            1: mem_write <= result[7:0];
            2: mem_write <= result[15:8];
            3: mem_write <= result[23:16];
            4: mem_write <= result[31:24];
          endcase

          push_count <= push_count - 1;
          sp <= sp_dec; // page-1 wrap in emulation mode
          state <= STATE_PUSH_2;
        end
      STATE_PUSH_2:
        begin
          mem_bus_enable <= 0;
          mem_write_enable <= 0;

          if (push_count == 0) begin
            if (instruction == 8'h00 || instruction == 8'h02) begin
              // BRK/COP: read the vector (ea) into PC, PBR = 0.
              source <= 0;
              size_imm <= 2;
              next_state <= STATE_JUMP_LONG;
              state <= STATE_FETCH_IMMEDIATE_0;
            end else
              state <= STATE_FETCH_OP_0;
          end else
            state <= STATE_PUSH_1;
        end
      STATE_POP_0:
        begin
          mem_address <= sp_inc; // page-1 wrap in emulation mode
          mem_bus_enable <= 1;
          pop_count <= pop_count + 1;
          sp <= sp_inc;
          state <= STATE_POP_1;
        end
      STATE_POP_1:
        begin
          mem_bus_enable <= 0;

          case (pop_count)
            1: source[7:0]   <= mem_read;
            2: source[15:8]  <= mem_read;
            3: source[23:16] <= mem_read;
            4: source[31:24] <= mem_read;
          endcase

          if (pop_count == size_imm)
            state <= STATE_POP_WB;
          else
            state <= STATE_POP_0;
        end
      STATE_POP_WB:
        begin
          case (cc)
            2'b00:
              case (bbb)
                3'b000:
                  case (aaa)
                    OP_RTS: pc[15:0] <= source[15:0] + 16'd1; // pulled address + 1
                  endcase
                3'b010:
                  case (aaa)
                    // in emulation mode bits 5 (M) and 4 (X/B) stay 1.
                    OP_PLP: flags[7:0] <= is_emulation_8 ? (source[7:0] | 8'h30) : source[7:0];
                    OP_PLA:
                      case (size_m)
                        SIZE_8:  reg_a[7:0]  <= source[7:0];
                        SIZE_16: reg_a[15:0] <= source[15:0];
                        SIZE_32: reg_a[31:0] <= source[31:0];
                      endcase
                  endcase
              endcase
            2'b10:
              case (bbb)
                3'b110:
                  case (aaa)
                    OP_PLX:
                      case (size_x)
                        SIZE_8:  reg_x[7:0]  <= source[7:0];
                        SIZE_16: reg_x[15:0] <= source[15:0];
                        SIZE_32: reg_x[31:0] <= source[31:0];
                      endcase
                    OP_PLY:
                      case (size_x)
                        SIZE_8:  reg_y[7:0]  <= source[7:0];
                        SIZE_16: reg_y[15:0] <= source[15:0];
                        SIZE_32: reg_y[31:0] <= source[31:0];
                      endcase
                  endcase
              endcase
            2'b11:
              case (bbb)
                3'b010:
                  case (aaa)
                    OP_RTL: begin pbr <= source[23:16]; pc <= source[15:0] + 16'd1; end // + 1
                    OP_PLD: dr <= source;
                    OP_PLB: dbr <= source;
                  endcase
              endcase
          endcase

          // PLA, PLX, PLY, PLB, PLD set N and Z (they used to leave them unchanged).
          if (cc == 2'b00 && bbb == 3'b010 && aaa == OP_PLA) set_nz(source, size_m);
          if (cc == 2'b10 && bbb == 3'b110 && (aaa == OP_PLX || aaa == OP_PLY)) set_nz(source, size_x);
          if (cc == 2'b11 && bbb == 3'b010 && aaa == OP_PLB) set_nz(source, SIZE_8);
          if (cc == 2'b11 && bbb == 3'b010 && aaa == OP_PLD) set_nz(source, SIZE_16);

          state <= STATE_FETCH_OP_0;
        end
      STATE_JUMP_LONG:
        begin
          pbr <= source[23:16];
          pc[15:0] <= source[15:0];
          result <= { pbr, pc[15:0] - 16'd1 }; // JSL pushes PC-1
          size_imm <= 3;

          if (aaa == OP_JSL)
            state <= STATE_PUSH_0;
          else
            state <= STATE_FETCH_OP_0;
        end
      STATE_CALC_PER:
        begin
          // PER (0x62) pushes PC + 16-bit displacement; PEA/PEI push
          // the operand (PER used to push the raw displacement).
          if (cc == 2'b10)
            result <= pc[15:0] + source[15:0];
          else
            result <= source[15:0];
          state <= STATE_PUSH_0;
        end
      STATE_CALC_PEI_0:
        begin
          mem_address <= { pbr, pc };
          mem_bus_enable <= 1;
          pc <= pc + 1;
          state <= STATE_CALC_PEI_1;
        end
      STATE_CALC_PEI_1:
        begin
          ea <= { 8'h00, dr + { 8'h00, mem_read } }; // PEI reads (D + dp); D used to be ignored
          mem_bus_enable <= 0;
          state <= STATE_FETCH_IMMEDIATE_0;
        end
      STATE_RTI_0:
        begin
          mem_address <= sp_inc; // page-1 wrap in emulation mode
          mem_bus_enable <= 1;
          immediate_count <= immediate_count + 1;
          sp <= sp_inc;
          state <= STATE_RTI_1;
        end
      STATE_RTI_1:
        begin
          mem_bus_enable <= 0;

          case (immediate_count)
            // only P[7:0]; this used to zero-extend into E16/E8 (left emulation mode).
            1: flags[7:0] <= is_emulation_8 ? (mem_read | 8'h30) : mem_read;
            2: pc[7:0]  <= mem_read;
            3: pc[15:8] <= mem_read;
            4: pbr[7:0] <= mem_read;
          endcase

          if (immediate_count == size_imm)
            state <= STATE_FETCH_OP_0;
          else
            state <= STATE_RTI_0;
        end
      STATE_STZ:
        begin
          result <= 0;
          state <= STATE_WRITEBACK_MEM_0;
        end
      STATE_MOVE_BLOCK_0:
        begin
          if (size_x == SIZE_8) begin reg_x[15:8] <= 0; reg_y[15:8] <= 0; end

          if (size_x == SIZE_32) begin
            state <= STATE_MOVE_BLOCK_2;
          end else begin
            mem_bus_enable <= 1;
            mem_address <= { pbr, pc };
            pc <= pc + 1;
            state <= STATE_MOVE_BLOCK_1;
          end
        end
      STATE_MOVE_BLOCK_1:
        begin
          // The first operand byte is the destination bank (it also
          // becomes DBR), the second the source bank (W65C816S datasheet
          // 3.5.9: opcode, dstbnk, srcbnk; W65C832 datasheet 3.5.24, 8.19).
          // The assembler syntax stays "mvn src,dst". The source bank used
          // to be read first. The 65832 form with a 32-bit index has no
          // bank operands (above).
          case (immediate_count)
            0:
              begin
                dbr <= mem_read;
                state <= STATE_MOVE_BLOCK_0;
              end
            1:
              begin
                block_source <= mem_read;
                state <= STATE_MOVE_BLOCK_2;
              end
          endcase

          immediate_count <= immediate_count + 1;
          mem_bus_enable <= 0;
        end
      STATE_MOVE_BLOCK_2:
        begin
          if (size_x == SIZE_32)
            mem_address <= { reg_x };
          else
            mem_address <= { block_source, reg_x[15:0] };

          mem_bus_enable <= 1;
          state <= STATE_MOVE_BLOCK_3;
        end
      STATE_MOVE_BLOCK_3:
        begin
          mem_bus_enable <= 0;
          mem_write <= mem_read;
          state <= STATE_MOVE_BLOCK_4;
        end
      STATE_MOVE_BLOCK_4:
        begin
          if (size_x == SIZE_32)
            mem_address <= { reg_y };
          else
            mem_address <= { dbr, reg_y[15:0] };

          mem_bus_enable <= 1;
          mem_write_enable <= 1;
          state <= STATE_MOVE_BLOCK_5;
        end
      STATE_MOVE_BLOCK_5:
        begin
          mem_bus_enable <= 0;
          mem_write_enable <= 0;

          // X and Y step at their register width. 8-bit index
          // (X = 1): X/Y[7:0] wrap $FF <-> $00 within page 0 of the bank
          // (65816; X/Y[31:8] stay 0). 16-bit: X/Y[15:0]. 32-bit (65832
          // 1-byte form): the full registers, so the 24-bit addresses cross
          // 64K banks. X/Y[15:0] used to step in every case.
          case (size_x)
            SIZE_8:
              if (bbb == 3'b101) begin
                reg_x[7:0] <= reg_x[7:0] + 8'd1;
                reg_y[7:0] <= reg_y[7:0] + 8'd1;
              end else begin
                reg_x[7:0] <= reg_x[7:0] - 8'd1;
                reg_y[7:0] <= reg_y[7:0] - 8'd1;
              end
            SIZE_32:
              if (bbb == 3'b101) begin
                reg_x <= reg_x + 1;
                reg_y <= reg_y + 1;
              end else begin
                reg_x <= reg_x - 1;
                reg_y <= reg_y - 1;
              end
            default:
              if (bbb == 3'b101) begin
                reg_x[15:0] <= reg_x[15:0] + 1;
                reg_y[15:0] <= reg_y[15:0] + 1;
              end else begin
                reg_x[15:0] <= reg_x[15:0] - 1;
                reg_y[15:0] <= reg_y[15:0] - 1;
              end
          endcase

          // The count. The 65832 1-byte form (32-bit index) with
          // 32-bit A counts with all of A; otherwise the count is the 16-bit
          // C (A[15:0], 65816) and A[31:16] is kept (8/16-bit A width rule).
          // All of A used to be decremented with a 32-bit index, but the loop
          // ended on A[15:0] = 0.
          if (size_x == SIZE_32 && size_m == SIZE_32) begin
            reg_a <= reg_a - 1;
            if (reg_a == 0)
              state <= STATE_FETCH_OP_0;
            else
              state <= STATE_MOVE_BLOCK_2;
          end else begin
            reg_a[15:0] <= reg_a[15:0] - 1;
            if (reg_a[15:0] == 0)
              state <= STATE_FETCH_OP_0;
            else
              state <= STATE_MOVE_BLOCK_2;
          end
        end
      STATE_TEST_BITS:
        begin
          case (size_m)
            SIZE_8:
              begin
                flags[FLAG_Z] <= (source[7:0] & reg_a[7:0]) == 0; // parenthesised (== binds tighter than &)

                if (bbb[2] == 0)
                  result[7:0] <= source[7:0] |  reg_a[7:0];
                else
                  result[7:0] <= source[7:0] & ~reg_a[7:0];
              end
            SIZE_16:
              begin
                flags[FLAG_Z] <= (source[15:0] & reg_a[15:0]) == 0; // parenthesised (== binds tighter than &)

                if (bbb[2] == 0)
                  result[15:0] <= source[15:0] |  reg_a[15:0];
                else
                  result[15:0] <= source[15:0] & ~reg_a[15:0];
              end
            SIZE_32:
              begin
                flags[FLAG_Z] <= (source[31:0] & reg_a[31:0]) == 0; // parenthesised (== binds tighter than &)

                if (bbb[2] == 0)
                  result[31:0] <= source[31:0] |  reg_a[31:0];
                else
                  result[31:0] <= source[31:0] & ~reg_a[31:0];
              end
          endcase

          state <= STATE_WRITEBACK_MEM_0;
        end
      STATE_JMP_ABS_0:
        begin
          mem_address <= { pbr, pc };
          mem_bus_enable <= 1;
          pc <= pc + 1;
          state <= STATE_JMP_ABS_1;
        end
      STATE_JMP_ABS_1:
        begin
          if (indirect_count == 0) begin
            ea_indirect[7:0] <= mem_read;
            state <= STATE_JMP_ABS_0;
          end else begin
            if (bbb == 3'b011 || instruction == 8'hdc) begin // JML [abs] not indexed
              ea_indirect[15:8] <= mem_read;
              state <= STATE_JMP_ABS_2;
            end else begin
              if (size_x == SIZE_8)
                ea_indirect <= { mem_read, ea_indirect[7:0] } + reg_x[7:0];
              else
                ea_indirect <= { mem_read, ea_indirect[7:0] } + reg_x[15:0];

              state <= STATE_JMP_ABS_2;
            end
          end

          indirect_count <= indirect_count + 1;

          mem_bus_enable <= 0;
        end
      STATE_JMP_ABS_2:
        begin
          // JMP (abs) and JML [abs] read the pointer from bank 0,
          // JMP/JSR (abs,X) from the program bank (65816).
          mem_address <= { (bbb == 3'b011 || instruction == 8'hdc) ? 8'h00 : pbr, ea_indirect };
          mem_bus_enable <= 1;
          ea_indirect <= ea_indirect + 1;
          state <= STATE_JMP_ABS_3;
        end
      STATE_JMP_ABS_3:
        begin
          if (immediate_count == 0) begin
            source[7:0] <= mem_read;
            state <= STATE_JMP_ABS_2;
          end else if (instruction == 8'hdc && immediate_count == 1) begin
            // JML [abs]: third pointer byte is the new PBR.
            source[15:8] <= mem_read;
            state <= STATE_JMP_ABS_2;
          end else if (instruction == 8'hdc) begin
            pbr <= mem_read;
            pc <= source[15:0];
            state <= STATE_FETCH_OP_0;
          end else begin
            pc <= { mem_read, source[7:0] };

            if (aaa[2] == 1) begin
              // JSR.
              size_imm <= 2;
              result <= pc[15:0] - 16'd1; // JSR (abs,X) pushes PC-1
              state <= STATE_PUSH_0;
            end else begin
              state <= STATE_FETCH_OP_0;
            end
          end

          immediate_count <= immediate_count + 1;

          mem_bus_enable <= 0;
        end
      STATE_ERROR:
        begin
          state <= STATE_ERROR;
          mem_bus_enable <= 0;
          mem_write_enable <= 0;
        end
      STATE_HALTED:
        begin
          if (!button_halt) begin
            state <= STATE_FETCH_OP_0;
            if (is_emulation_8) flags[FLAG_B] <= 0;
          end else begin
            if (is_emulation_8) flags[FLAG_B] <= 1;
          end

          mem_bus_enable <= 0;
          mem_write_enable <= 0;
        end
    endcase
end

memory_bus memory_bus_0(
  .address        (mem_address),
  .data_in        (mem_write),
  .data_out       (mem_read),
  .bus_enable     (mem_bus_enable),
  .write_enable   (mem_write_enable),
  .bus_halt       (mem_bus_halted),
  .clk            (clk),
  .raw_clk        (raw_clk),
  .speaker_p      (speaker_p),
  .speaker_m      (speaker_m),
  .ioport_0       (ioport_0),
  .ioport_0       (ioport_0),
  .ioport_1       (ioport_1),
  .ioport_2       (ioport_2),
  .ioport_3       (ioport_3),
  .ioport_4       (ioport_4),
  .button_0       (button_0),
  .spi_clk_0      (spi_clk_0),
  .spi_mosi_0     (spi_mosi_0),
  .spi_miso_0     (spi_miso_0),
  .spi_cs_1       (spi_cs_1),
  .spi_clk_1      (spi_clk_1),
  .spi_mosi_1     (spi_mosi_1),
  .spi_miso_1     (spi_miso_1),
  .uart_tx_0      (uart_tx_0),
  .uart_rx_0      (uart_rx_0),
  //.windbond_reset (windbond_reset),
  //.windbond_wp    (windbond_wp),
  //.windbond_do    (windbond_do),
  //.windbond_di    (windbond_di),
  //.windbond_clk   (windbond_clk),
  //.windbond_cs    (windbond_cs),
  .sd_card_do     (sd_card_do),
  .sd_card_di     (sd_card_di),
  .sd_card_clk    (sd_card_clk),
  .sd_card_cs     (sd_card_cs),
  //.debug          (debug),
  .reset          (mem_bus_reset)
);

addressing_mode addressing_mode_0
(
  .cc          (cc),
  .bbb         (bbb),
  .aaa         (aaa),
  .mode        (addressing_mode),
  .extra_bytes (extra_bytes)
);

reg_mode reg_mode_0
(
  .e16    (flag_e16),
  .e8     (flag_e8),
  .m      (flag_m),
  .x      (flag_x),
  .size_m (size_m),
  .size_x (size_x)
);

endmodule

