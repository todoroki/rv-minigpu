module lsu #(
    parameter int NUM_THREADS = 4
) (
    input  logic [NUM_THREADS-1:0] active_mask,
    input  logic [31:0]            addr       [NUM_THREADS],
    input  logic [31:0]            rs2_data   [NUM_THREADS],
    input  logic                   mem_read,
    input  logic                   mem_write,
    input  logic [2:0]             funct3,
    output logic [NUM_THREADS-1:0] dmem_re,
    output logic [31:0]            dmem_addr  [NUM_THREADS],
    output logic [3:0]             dmem_wstrb [NUM_THREADS],
    output logic [31:0]            dmem_wdata [NUM_THREADS],
    input  logic [31:0]            dmem_rdata [NUM_THREADS],
    output logic [31:0]            load_data  [NUM_THREADS]
);
    for (genvar t = 0; t < NUM_THREADS; t++) begin : gen_lane
        logic [1:0] byte_off;
        logic       lane_re;
        logic       lane_we;

        assign lane_re    = active_mask[t] && mem_read;
        assign lane_we    = active_mask[t] && mem_write;
        assign dmem_re[t] = lane_re;
        assign byte_off   = addr[t][1:0];

        // Word-aligned address for memory bus (gated by active_mask)
        assign dmem_addr[t] = (lane_re || lane_we) ? {addr[t][31:2], 2'b00} : 32'd0;

        always_comb begin
            dmem_wstrb[t] = 4'b0000;
            dmem_wdata[t] = 32'd0;
            if (lane_we) begin
                unique case (funct3)
                    3'h0: begin // SB
                        dmem_wstrb[t] = 4'b0001 << byte_off;
                        dmem_wdata[t] = {24'd0, rs2_data[t][7:0]} << (8 * byte_off);
                    end
                    3'h1: begin // SH
                        dmem_wstrb[t] = 4'b0011 << byte_off;
                        dmem_wdata[t] = {16'd0, rs2_data[t][15:0]} << (8 * byte_off);
                    end
                    3'h2: begin // SW
                        dmem_wstrb[t] = 4'b1111;
                        dmem_wdata[t] = rs2_data[t];
                    end
                    default: begin
                        dmem_wstrb[t] = 4'b0000;
                        dmem_wdata[t] = 32'd0;
                    end
                endcase
            end
        end

        logic [15:0] shifted_rdata;
        assign shifted_rdata = 16'(dmem_rdata[t] >> (8 * byte_off));

        always_comb begin
            load_data[t] = 32'd0;
            if (lane_re) begin
                unique case (funct3)
                    3'h0:    load_data[t] = {{24{shifted_rdata[7]}}, shifted_rdata[7:0]};   // LB
                    3'h1:    load_data[t] = {{16{shifted_rdata[15]}}, shifted_rdata[15:0]}; // LH
                    3'h2:    load_data[t] = dmem_rdata[t];                                  // LW
                    3'h4:    load_data[t] = {24'd0, shifted_rdata[7:0]};                    // LBU
                    3'h5:    load_data[t] = {16'd0, shifted_rdata[15:0]};                   // LHU
                    default: load_data[t] = 32'd0;
                endcase
            end
        end
    end
endmodule
