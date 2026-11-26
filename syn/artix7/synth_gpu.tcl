# Out-of-context Vivado synthesis of the Tessera GPU core, scaled for a
# mid-range Artix-7 (Nexys Video class): 640x480 render target with no pixel
# replication, 256 triangles per frame, 100 MHz core clock, 25.2 MHz pixel clock.
#   vivado -mode batch -source syn/artix7/synth_gpu.tcl   (run from build/artix7)
set part xc7a200tsbg484-1
set root [file normalize [file join [file dirname [info script]] .. ..]]
set srcs [list \
    rtl/common/tsr_ram_sdp.v rtl/common/tsr_sync.v \
    rtl/video/tsr_video_timing.v rtl/video/tsr_tmds_enc.v rtl/video/tsr_scanout.v \
    rtl/gpu/tsr_divider.v rtl/gpu/tsr_setup.v rtl/gpu/tsr_store.v rtl/gpu/tsr_raster.v \
    rtl/gpu/tsr_cmdproc.v rtl/gpu/tsr_gpu.v]
foreach f $srcs { read_verilog [file join $root $f] }

synth_design -top tsr_gpu -part $part -mode out_of_context \
    -include_dirs [file join $root rtl common] \
    -generic RT_W=640 -generic RT_H=480 -generic SCALE_LOG2=0 -generic MAX_TRIS=256

create_clock -name clk_core -period 10.000 [get_ports clk_core]
create_clock -name clk_pix  -period 39.683 [get_ports clk_pix]
set_clock_groups -asynchronous -group clk_core -group clk_pix

report_utilization -file util.txt
report_timing_summary -max_paths 5 -file timing.txt
puts "TESSERA: synthesis done"
