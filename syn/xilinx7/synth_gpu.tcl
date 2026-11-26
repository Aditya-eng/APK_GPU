# Out-of-context Vivado synthesis of the Tessera GPU core, scaled for a larger
# 7-series part: 640x480 render target with no pixel replication, 256 triangles
# per frame, 100 MHz core clock, 25.2 MHz pixel clock.
# Run through syn/xilinx7/run.py, which starts Vivado in build/xilinx7 with the
# SPU microcode image there and passes the part as the first -tclargs value.
# Paths are relative on purpose: Vivado's read_verilog splits absolute paths
# that contain spaces.
set part [lindex $argv 0]
set srcs [list \
    ../../rtl/common/tsr_ram_sdp.v ../../rtl/common/tsr_sync.v \
    ../../rtl/video/tsr_video_timing.v ../../rtl/video/tsr_tmds_enc.v ../../rtl/video/tsr_scanout.v \
    ../../rtl/gpu/tsr_divider.v ../../rtl/gpu/tsr_spu.v ../../rtl/gpu/tsr_store.v \
    ../../rtl/gpu/tsr_raster.v ../../rtl/gpu/tsr_cmdproc.v ../../rtl/gpu/tsr_gpu.v]
foreach f $srcs { read_verilog $f }

synth_design -top tsr_gpu -part $part -mode out_of_context \
    -include_dirs ../../rtl/common \
    -generic RT_W=640 -generic RT_H=480 -generic SCALE_LOG2=0 -generic MAX_TRIS=256

create_clock -name clk_core -period 10.000 [get_ports clk_core]
create_clock -name clk_pix  -period 39.683 [get_ports clk_pix]
set_clock_groups -asynchronous -group clk_core -group clk_pix

report_utilization -file util.txt
report_timing_summary -max_paths 5 -file timing.txt
puts "TESSERA: synthesis done"
