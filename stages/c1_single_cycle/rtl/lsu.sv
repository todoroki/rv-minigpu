module lsu (
    input  logic [31:0] addr,
    input  logic [31:0] rs2_data,
    input  logic        mem_read,
    input  logic        mem_write,
    input  logic [2:0]  funct3,
    output logic [31:0] dmem_addr,
    output logic [3:0]  dmem_wstrb,
    output logic [31:0] dmem_wdata,
    input  logic [31:0] dmem_rdata,
    output logic [31:0] load_data
);
    logic [1:0] byte_off;
    assign byte_off = addr[1:0];

    // Word-aligned address for memory bus
    assign dmem_addr = (mem_read || mem_write) ? {addr[31:2], 2'b00} : 32'd0;

    always_comb begin
        dmem_wstrb = 4'b0000;
        dmem_wdata = 32'd0;
        if (mem_write) begin
            unique case (funct3)
                3'h0: begin // SB
                    dmem_wstrb = 4'b0001 << byte_off;
                    dmem_wdata = {24'd0, rs2_data[7:0]} << (8 * byte_off);
                end
                3'h1: begin // SH
                    dmem_wstrb = 4'b0011 << byte_off;
                    dmem_wdata = {16'd0, rs2_data[15:0]} << (8 * byte_off);
                end
                3'h2: begin // SW
                    dmem_wstrb = 4'b1111;
                    dmem_wdata = rs2_data;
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
        if (mem_read) begin
            unique case (funct3)
                3'h0:    load_data = {{24{shifted_rdata[7]}}, shifted_rdata[7:0]};   // LB
                3'h1:    load_data = {{16{shifted_rdata[15]}}, shifted_rdata[15:0]}; // LH
                3'h2:    load_data = dmem_rdata;                                     // LW
                3'h4:    load_data = {24'd0, shifted_rdata[7:0]};                    // LBU
                3'h5:    load_data = {16'd0, shifted_rdata[15:0]};                   // LHU
                default: load_data = 32'd0;
            endcase
        end
    end
endmodule
