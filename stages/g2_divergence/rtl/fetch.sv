module fetch #(
    parameter int NUM_THREADS = 4
) (
    input  logic                   clk,
    input  logic                   rst_n,
    input  logic                   is_exit,
    input  logic                   is_call,
    input  logic                   is_ret,
    input  logic [31:0]            next_pc    [NUM_THREADS],
    input  logic [NUM_THREADS-1:0] stall_mask,
    output logic                   any_eligible,
    output logic [NUM_THREADS-1:0] active_mask,
    output logic [31:0]            pc,
    output logic [31:0]            imem_addr,
    input  logic [31:0]            imem_rdata,
    output logic [31:0]            inst,
    output logic                   depth_error,
    output logic                   warp_done
);
    logic [31:0]            thread_pc    [NUM_THREADS];
    logic [7:0]             call_depth   [NUM_THREADS];
    logic [NUM_THREADS-1:0] exited;
    logic [NUM_THREADS-1:0] eligible;

    assign eligible = ~exited & ~stall_mask;

    reconverge #(
        .NUM_THREADS (NUM_THREADS)
    ) u_reconverge (
        .pc           (thread_pc),
        .call_depth   (call_depth),
        .eligible     (eligible),
        .any_eligible (any_eligible),
        .fetch_pc     (pc),
        .active_mask  (active_mask)
    );

    assign imem_addr = pc;
    assign inst      = imem_rdata;
    assign warp_done = &exited;

    always_comb begin
        depth_error = 1'b0;
        if (any_eligible && !is_exit) begin
            for (int t = 0; t < NUM_THREADS; t++) begin
                if (active_mask[t]) begin
                    if (is_call && (call_depth[t] == 8'hFF)) begin
                        depth_error = 1'b1;
                    end
                    if (is_ret && (call_depth[t] == 8'h00)) begin
                        depth_error = 1'b1;
                    end
                end
            end
        end
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            for (int t = 0; t < NUM_THREADS; t++) begin
                thread_pc[t]  <= 32'h0000_0000;
                call_depth[t] <= 8'd0;
                exited[t]     <= 1'b0;
            end
        end else if (any_eligible) begin
            for (int t = 0; t < NUM_THREADS; t++) begin
                if (active_mask[t]) begin
                    if (is_exit) begin
                        exited[t] <= 1'b1;
                    end else begin
                        thread_pc[t] <= next_pc[t];
                        if (is_call) begin
                            call_depth[t] <= call_depth[t] + 8'd1;
                        end else if (is_ret) begin
                            call_depth[t] <= call_depth[t] - 8'd1;
                        end
                    end
                end
            end
        end
    end
endmodule
