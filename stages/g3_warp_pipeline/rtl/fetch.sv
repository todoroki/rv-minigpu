module fetch #(
    parameter int NUM_THREADS = 4
) (
    input  logic                   clk,
    input  logic                   rst_n,
    // Issue stage inputs
    input  logic                   issue_fire,
    input  logic                   issue_is_ctrl,
    input  logic [NUM_THREADS-1:0] stall_mask,
    // EX resolution inputs (gated by ex_fire)
    input  logic                   ex_fire,
    input  logic                   ex_is_ctrl,
    input  logic                   ex_is_exit,
    input  logic                   ex_is_call,
    input  logic                   ex_is_ret,
    input  logic [NUM_THREADS-1:0] ex_active_mask,
    input  logic [31:0]            ex_next_pc [NUM_THREADS],
    // Outputs
    output logic                   pc_pending,
    output logic                   any_eligible,
    output logic [NUM_THREADS-1:0] active_mask,
    output logic [31:0]            pc,
    output logic [31:0]            imem_addr,
    input  logic [31:0]            imem_rdata,
    output logic [31:0]            inst,
    output logic                   depth_error,
    output logic                   warp_done
);
    logic [31:0]            thread_pc  [NUM_THREADS];
    logic [7:0]             call_depth [NUM_THREADS];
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
        if (ex_fire && ex_is_ctrl && !ex_is_exit) begin
            for (int t = 0; t < NUM_THREADS; t++) begin
                if (ex_active_mask[t]) begin
                    if (ex_is_call && (call_depth[t] == 8'hFF)) begin
                        depth_error = 1'b1;
                    end
                    if (ex_is_ret && (call_depth[t] == 8'h00)) begin
                        depth_error = 1'b1;
                    end
                end
            end
        end
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            pc_pending <= 1'b0;
            for (int t = 0; t < NUM_THREADS; t++) begin
                thread_pc[t]  <= 32'h0000_0000;
                call_depth[t] <= 8'd0;
                exited[t]     <= 1'b0;
            end
        end else begin
            // 1. Issue stage update (non-control instructions advance PC immediately)
            if (issue_fire) begin
                if (issue_is_ctrl) begin
                    pc_pending <= 1'b1;
                end else begin
                    for (int t = 0; t < NUM_THREADS; t++) begin
                        if (active_mask[t]) begin
                            thread_pc[t] <= pc + 32'd4;
                        end
                    end
                end
            end

            // 2. EX stage resolution for control instructions (gated by ex_fire)
            if (ex_fire && ex_is_ctrl) begin
                pc_pending <= 1'b0;
                for (int t = 0; t < NUM_THREADS; t++) begin
                    if (ex_active_mask[t]) begin
                        if (ex_is_exit) begin
                            exited[t] <= 1'b1;
                        end else begin
                            thread_pc[t] <= ex_next_pc[t];
                            if (ex_is_call) begin
                                call_depth[t] <= call_depth[t] + 8'd1;
                            end else if (ex_is_ret) begin
                                call_depth[t] <= call_depth[t] - 8'd1;
                            end
                        end
                    end
                end
            end
        end
    end
endmodule
