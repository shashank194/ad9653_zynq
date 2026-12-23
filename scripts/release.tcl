# Shared Vivado release and project policy. Never upgrade another release's XPR in place.
proc adc_release {} {
    set actual [version -short]
    if {![regexp {^(2023\.[12]|2026\.1)($|[.[:space:]])} $actual -> rel]} {
        error "Unsupported Vivado $actual. Use 2023.1, 2023.2 or 2026.1."
    }
    if {[info exists ::env(AD9653_RELEASE)] && $::env(AD9653_RELEASE) ne $rel} {
        error "Selected $::env(AD9653_RELEASE) but Vivado reports $actual. Check the launcher path."
    }
    return $rel
}
proc adc_projects {root} {
    set rel [adc_release]
    if {$rel eq "2023.1"} {
        return [file join $root vivado]
    }
    return [file join $root vivado $rel]
}
proc adc_output {root} {
    set output [file join $root build [adc_release]]
    file mkdir $output
    return $output
}
proc adc_catalog {project} {
    if {![llength [get_parts -quiet xc7z020clg400-1]]} {
        error "Install Zynq-7000 device support (xc7z020clg400-1) for Vivado [adc_release]."
    }
    set required {axis_data_fifo}
    if {$project eq "ad9653_zynq"} {
        lappend required processing_system7 axi_dma axi_gpio smartconnect \
            proc_sys_reset xlslice xlconstant xlconcat
    }
    if {$project eq "ad9653_zynq" && [adc_release] ne "2026.1"} {
        lappend required axi_interconnect
    }
    set missing {}
    foreach name $required {
        set revision *
        if {$name eq "axis_data_fifo"} {
            set revision 2.0
        }
        if {![llength [get_ipdefs -quiet xilinx.com:ip:${name}:$revision]]} {
            lappend missing $name
        }
    }
    if {[llength $missing]} {
        error "Missing catalog IP in Vivado [adc_release]: $missing. Check the IP catalog and device support."
    }
}
proc adc_verify {project out} {
    if {[get_property PART [current_project]] ne "xc7z020clg400-1"} {
        error "Unexpected target device. Expected xc7z020clg400-1."
    }
    set report [file join $out ${project}_ip_status.rpt]
    report_ip_status -file $report
    puts "AD9653 IP status: $report"
    set locked [get_ips -quiet -filter {IS_LOCKED == 1}]
    if {[llength $locked]} {
        error "Locked IP: $locked. Review $report. No automatic IP upgrade performed."
    }
    if {$project eq "ad9653_axis"} {
        set fifo [get_ips -quiet axis_data_fifo_0]
    } else {
        foreach cell {ps7 adc_if adc_fifo axi_dma_0 axi_hp_sc gpio_ctrl gpio_status gpio_spi} {
            if {![llength [get_bd_cells -quiet /$cell]]} {
                error "Required BD cell missing: $cell"
            }
        }
        set fifo [get_bd_cells /adc_fifo]
    }
    if {[llength $fifo] != 1} {
        error "Expected one AXI4-Stream data FIFO in $project."
    }
    foreach {key value} {TDATA_NUM_BYTES 8 TUSER_WIDTH 2 HAS_TKEEP 1 HAS_TLAST 1 IS_ACLK_ASYNC 1 HAS_RD_DATA_COUNT 1} {
        set actual [get_property CONFIG.$key $fifo]
        if {$actual eq "true"} {
            set actual 1
        }
        if {$actual ne $value} {
            error "$fifo: CONFIG.$key is '$actual'; expected '$value'. See $report"
        }
    }
    if {[get_property CONFIG.FIFO_DEPTH $fifo] ni {1024 2048 4096}} {
        error "Unsupported FIFO depth on $fifo"
    }
}
# The create scripts take their arguments in the caller's scope under Tcl source.
proc adc_generate {base project} {
    if {$project eq "ad9653_axis"} {
        set generator create_project.tcl
        set argv {4096}
    } else {
        set generator create_zynq_bd.tcl
        set argv {4096 0}
    }
    set argc [llength $argv]
    source [file join $base scripts $generator]
}
proc adc_open {base project out} {
    set dir [file join [adc_projects $base] $project]
    set xpr [file join $dir $project.xpr]
    set creating [expr {![file isfile $xpr]}]
    if {$creating} {
        puts "AD9653 creating native Vivado [adc_release] project: $xpr"
        adc_generate $base $project
    } else {
        open_project $xpr
        adc_catalog $project
        if {$project eq "ad9653_zynq"} {
            open_bd_design [get_files system.bd]
        }
    }
    adc_verify $project $out
    return $dir
}
