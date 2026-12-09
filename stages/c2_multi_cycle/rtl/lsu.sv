module lsu (
    input  logic [31:0] addr,
    input  logic [31:0] wdata_in,
    input  logic        is_load,
    input  logic        is_store,
    input  logic [1:0]  mem_size,
    input  logic        mem_unsigned,
    output logic [31:0] dmem_addr,
    output logic [3:0]  dmem_wstrb,
    output logic [31:0] dmem_wdata,
    input  logic [31:0] dmem_rdata,
    output logic [31:0] load_data
);
    logic [1:0] byte_off;
    assign byte_off = addr[1:0];

    assign dmem_addr = (is_load || is_store) ? {addr[31:2], 2'b00} : 32'd0;

    always_comb begin
        dmem_wstrb = 4'b0000;
        dmem_wdata = 32'd0;
        if (is_store) begin
            unique case (mem_size)
                2'd0: begin // SB
                    dmem_wstrb = 4'b0001 << byte_off;
                    dmem_wdata = {24'd0, wdata_in[7:0]} << (8 * byte_off);
                end
                2'd1: begin // SH
                    dmem_wstrb = 4'b0011 << byte_off;
                    dmem_wdata = {16'd0, wdata_in[15:0]} << (8 * byte_off);
                end
                2'd2: begin // SW
                    dmem_wstrb = 4'b1111;
                    dmem_wdata = wdata_in;
                end
                default: begin
                    dmem_wstrb = 4'b0000;
                    dmem_wdata = 32'd0;
                end
            endcase
        end
    end

    logic [15:0] shifted_rdata;
    assign shifted_rdata = 16'(dmem_rdata >> (8 * byte_off));

    always_comb begin
        load_data = 32'd0;
        if (is_load) begin
            unique case ({mem_unsigned, mem_size})
                3'b0_00: load_data = {{24{shifted_rdata[7]}}, shifted_rdata[7:0]};   // LB
                3'b0_01: load_data = {{16{shifted_rdata[15]}}, shifted_rdata[15:0]}; // LH
                3'b0_10: load_data = dmem_rdata;                                     // LW
                3'b1_00: load_data = {24'd0, shifted_rdata[7:0]};                    // LBU
                3'b1_01: load_data = {16'd0, shifted_rdata[15:0]};                   // LHU
                default: load_data = 32'd0;
            endcase
        end
    end
endmodule
