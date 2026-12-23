# Reopen the selected release or generate its projects natively from source.
set adc_root [file dirname [file dirname [file normalize [info script]]]]
source [file join $adc_root scripts release.tcl]
set adc_mode inspect
if {[info exists ::env(AD9653_ACTION)]} {
    set adc_mode $::env(AD9653_ACTION)
}
proc ad9653_check_log {path} {
    set descriptor [open $path r]
    set lines [split [read $descriptor] "\n"]
    close $descriptor
    set checks {}
    set result 0
    foreach line $lines {
        if {[regexp {^(ERROR|FATAL|CHECK [0-9]+ FAIL|RESULT .*FAIL)} $line]} {
            error "Test failure: $line"
        }
        if {[regexp {^CHECK ([0-9][0-9]) PASS} $line -> id]} {
            lappend checks $id
        }
        if {[regexp {^RESULT tb_ad9653_axis .*: PASS} $line]} {
            set result 1
        }
    }
    return [expr {$result && $checks eq {01 02 03 04 05 06 07 08 09 10 11 12}}]
}
proc ad9653_sim {base out} {
    set prj [adc_open $base ad9653_axis $out]
    set fs [get_filesets sim_1]
    set depth [get_property CONFIG.FIFO_DEPTH [get_ips axis_data_fifo_0]]
    if {$depth ni {1024 2048 4096}} {
        error "Unexpected FIFO depth: $depth"
    }
    set log [file join $prj ad9653_axis.sim sim_1 behav xsim simulate.log]
    if {[file exists $log]} {
        file rename $log [file join $out previous_simulate.log]
    }
    set_property top tb_ad9653_axis $fs
    set_property generic [list BITWISE_MODE=0 FIFO_DEPTH=$depth T_SAMPLE_NS=8.0 SYS_CLK_NS=7.0] $fs
    set_property xsim.simulate.runtime 0ns $fs
    set_property xsim.simulate.wdb [file join $out capture.wdb] $fs
    update_compile_order -fileset sim_1
    puts "AD9653 simulation: 125 MSPS, bytewise, FIFO $depth, 7 ns output clock"
    launch_simulation -simset sim_1 -mode behavioral
    set mst dut/u_master
    set rx  $mst/u_lvds_rx
    
    proc ad9653_group {title signals} {
        add_wave_divider $title
        foreach sig $signals {
            if {[catch {add_wave -radix hex $sig} message]} {
                puts "AD9653 wave unavailable: $sig ($message)"
            }
        }
    }
    
    foreach wave [get_waves -quiet *] { remove_wave $wave }
    
    ad9653_group "AD9653 LVDS pins" [list dco_p fco_p d1_p d0_p {d1_p[0]} {d0_p[0]} adc/sample_bus]
    ad9653_group "Receiver clocks and resets" [list rst $rx/idelay_rdy adc_clk $rx/adc_rst $rx/rx_rst $rx/dco_lost]
    ad9653_group "Deserialised words" [list $rx/bitslip $rx/fco_word $rx/d1_word $rx/d0_word]
    ad9653_group "Frame alignment" [list $mst/u_frame_align/state $mst/u_frame_align/slip_cnt $mst/aligned $mst/frame_err]
    ad9653_group "Samples (adc_clk)" [list $mst/sample_valid $mst/samples]
    ad9653_group "AXI4-Stream master -> FIFO (adc_clk)" [list enable packet_len \
        dut/adc_tvalid dut/adc_tready dut/adc_tdata dut/adc_tlast \
        dut/adc_tkeep dut/adc_tuser $mst/overflow_cnt]
    ad9653_group "FIFO -> consumer (sys_clk)" [list sys_clk m_tvalid m_tready m_tdata \
        m_tlast m_tkeep m_tuser fifo_rd_count]
    ad9653_group "Channels at the output" [list out_ch_a out_ch_b out_ch_c out_ch_d]
    ad9653_group "Status (sys_clk)" [list aligned dco_lost slip_cnt frame_err_cnt overflow_cnt]
    
    run all
    save_wave_config [file join $out capture.wcfg]
    set passed 0
    for {set i 0} {$i < 12} {incr i} {
        if {[file exists $log] && [ad9653_check_log $log]} {
            set passed 1
            break
        }
        after 250
    }
    if {[file exists $log]} {
        file copy $log [file join $out simulate.log]
    }
    if {!$passed} {
        error "Incomplete simulation log. Require CHECK 01-12 and final RESULT PASS. Inspect $log"
    }
    puts "AD9653 SIM PASS (12/12) - ADC through FIFO only. Artifacts: $out"
}
proc ad9653_build {out} {
    set synth [get_runs synth_1]
    set impl [get_runs impl_1]
    if {[get_property NEEDS_REFRESH $synth] || [get_property PROGRESS $synth] ne "100%"} {
        reset_run synth_1
        launch_runs synth_1 -jobs 2
        wait_on_run synth_1
    }
    if {![string match -nocase {*complete*} [get_property STATUS $synth]] || [get_property NEEDS_REFRESH $synth]} {
        error "Review synthesis: [get_property STATUS $synth]"
    }
    if {[get_property NEEDS_REFRESH $impl] || [get_property PROGRESS $impl] ne "100%"} {
        reset_run impl_1
        set step route_design
        if {[get_property STEPS.POST_ROUTE_PHYS_OPT_DESIGN.IS_ENABLED $impl]} {
            set step post_route_phys_opt_design
        }
        launch_runs impl_1 -to_step $step -jobs 2
        wait_on_run impl_1
    }
    if {![string match -nocase {*complete*} [get_property STATUS $impl]] || [get_property NEEDS_REFRESH $impl]} {
        error "Review implementation: [get_property STATUS $impl]"
    }
    open_run impl_1
    report_timing_summary -delay_type min_max -report_unconstrained -file [file join $out timing_summary.rpt]
    report_utilization -file [file join $out utilization.rpt]
    report_cdc -details -file [file join $out cdc.rpt]
    report_drc -file [file join $out drc.rpt]
    set setup [get_property STATS.WNS $impl]
    set hold [get_property STATS.WHS $impl]
    puts "AD9653 IMPLEMENTATION: setup WNS = $setup ns, hold WHS = $hold ns"
    if {![string is double -strict $setup] || ![string is double -strict $hold]} {
        error "No numerical timing result. Inspect reports."
    }
    if {$setup < 0 || $hold < 0} {
        puts "AD9653 TIMING FAILED - do not release for hardware. See $out"
    } else {
        puts "AD9653 review constraints, CDC and all timing groups before sign-off. See $out"
    }
}
proc ad9653_inspect {base out} {
    adc_open $base ad9653_axis $out
    # Keep independent tops and generics for each unit. Do not reset user choices on reopen.
    set active [current_fileset -simset]
    set main [get_filesets sim_1]
    # Old automatic runs left a custom WDB destination. Do not overwrite archived captures.
    set wdb [get_property xsim.simulate.wdb $main]
    if {[string match -nocase "[file join $base build gui]/*/capture.wdb" [string map {\\ /} $wdb]]} {
        reset_property xsim.simulate.wdb $main
    }
    set units {
        sim_lvds       tb_ad9653_lvds_rx
        sim_frame      tb_ad9653_frame_align
        sim_reorder    tb_ad9653_bit_reorder
        sim_axis_if    tb_axis_master_if
    }
    foreach {name top} $units {
        if {[llength [get_filesets -quiet $name]]} {
            continue
        }
        set files [list [file join $base sim ${top}.v]]
        if {$name eq "sim_lvds"} {
            lappend files [file join $base sim ad9653_model.v]
        }
        foreach path $files {
            if {![file isfile $path]} {
                error "Missing simulation source: $path"
            }
        }
        create_fileset -simset $name
        set fs [get_filesets $name]
        set_property SOURCE_SET sources_1 $fs
        add_files -fileset $name -norecurse $files
        set_property top $top $fs
        set_property xsim.simulate.runtime 0ns $fs
    }
    current_fileset -simset $active
    puts "AD9653 inspection only. Active simulation set: $active. No run started."
}
proc ad9653_main {base mode} {
    set rel [adc_release]
    if {$mode ni {sim design full inspect}} {
        error "Unknown action"
    }
    set out [file join $base build gui ${rel}_[clock format [clock seconds] -format %Y%m%d_%H%M%S]_[pid]]
    file mkdir $out
    puts "AD9653 Vivado $rel - $mode : $out"
    if {$mode eq "inspect"} {
        ad9653_inspect $base $out
        return
    }
    if {$mode ne "design"} {
        ad9653_sim $base $out
        if {$mode eq "sim"} {
            return
        }
        close_sim
        close_project
    }
    adc_open $base ad9653_zynq $out
    if {$mode eq "full"} {
        validate_bd_design
        ad9653_build $out
    }
}
if {[catch {ad9653_main $adc_root $adc_mode} adc_reason adc_opts]} {
    puts stderr "AD9653 STOPPED: $adc_reason"
    return -options $adc_opts $adc_reason
}
