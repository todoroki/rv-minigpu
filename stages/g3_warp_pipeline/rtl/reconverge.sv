module reconverge #(
    parameter int NUM_THREADS = 4
) (
    input  logic [31:0]            pc         [NUM_THREADS],
    input  logic [7:0]             call_depth [NUM_THREADS],
    input  logic [NUM_THREADS-1:0] eligible,
    output logic                   any_eligible,
    output logic [31:0]            fetch_pc,
    output logic [NUM_THREADS-1:0] active_mask
);
    logic [7:0]  max_depth;
    logic [31:0] min_pc;

    always_comb begin
        any_eligible = |eligible;
        max_depth    = 8'd0;
        min_pc       = 32'hFFFF_FFFF;
        fetch_pc     = 32'd0;
        active_mask  = '0;

        if (any_eligible) begin
            // 1. Find maximum call_depth among eligible threads
            for (int t = 0; t < NUM_THREADS; t++) begin
                if (eligible[t] && (call_depth[t] > max_depth)) begin
                    max_depth = call_depth[t];
                end
            end

            // 2. Find unsigned minimum PC among eligible threads at max_depth
            for (int t = 0; t < NUM_THREADS; t++) begin
                if (eligible[t] && (call_depth[t] == max_depth) && (pc[t] < min_pc)) begin
                    min_pc = pc[t];
                end
            end

            fetch_pc = min_pc;

            // 3. Build active_mask for all eligible threads matching (max_depth, min_pc)
            for (int t = 0; t < NUM_THREADS; t++) begin
                active_mask[t] = eligible[t] &&
                                 (call_depth[t] == max_depth) &&
                                 (pc[t] == min_pc);
            end
        end
    end
endmodule
