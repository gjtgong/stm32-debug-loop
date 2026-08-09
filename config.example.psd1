# 注意：此文件必须保持 UTF-8 with BOM 编码（PS 5.1 的 Import-PowerShellDataFile
# 解析非 ASCII 内容需要 BOM；否则中文 expected_regex 会变成乱码、静默不匹配）
# stm32-debug-loop 板级配置模板 —— 复制为你的板子 profile 并填真实值
@{
    target = @{
        device    = 'STM32N647'                 # 仅作标识
        core      = 'cortex-m55'
        apid      = 1                            # GDB server -m：access_port_id
        interface = 'SWD'                        # -d 固定 SWD
        gdb_port  = 61234
        serial    = ''                           # ST-LINK SN；单探头可留空
    }
    cube_programmer = 'C:\ST\...\tools\bin'      # STM32_Programmer_CLI 所在目录（server -cp）
    gdb_server_exe  = ''                         # 留空自动搜 C:\ST 下的 ST-LINK_gdbserver.exe
    gdb_exe         = ''                         # 留空用 GNU Arm Embedded Toolchain 默认路径
    external_loader = ''                         # 外部 NOR flash 才需要；SRAM Debug 构建留空

    serial = @{
        console_port = ''                        # 兜底值；COM 口不固定，每次运行用 -ConsolePort 传当前端口
        baud         = 115200
    }

    project = @{
        elf                  = 'C:\path\to\app.elf'
        vector_table_address = '0x00000000'      # .isr_vector 实际 LMA（N6 Debug 是段基址+0x400）
        steady_state         = ''                # 可选：app 到达此符号/地址后 gdb 停住，register_read 读到确定状态；仅在需要确定性寄存器读时配置
        build_cmd            = ''                # 可选：headless 编译命令；空 = 不编译
    }

    judgment = @{
        expected_regex = 'boot complete|main'    # 命中=通过；空 = 只看 fail_regex
        fail_regex     = 'HardFault|ASSERT'
        capture_sec    = 15
    }

    reset = @{
        method = 'stlink_hard_reset'             # stlink_hard_reset | none（server_reset 暂未实现）
    }

    # 证据门：全部通过该轮才算"合格 pass"（judge=pass 之外的可选硬件证据）
    # register_read 二选一：mask+expect（精确）或 min+max（范围，mask 可选）；
    # file_check 为主机侧检查（文件存在 / 大小 / SHA256），无需目标硬件；
    # memory_dump：把内存区域 dump 成 .bin（SHA256 指纹）；per-region expect 可作断言（不带 = 纯留档）。
    evidence_check = @(
        @{ type = 'register_read'; address = '0x42000000'; width = 32; mask = 0x400; expect = 0x400; label = '示例：精确比较' },
        @{ type = 'file_check'; path = 'C:\path\to\app.elf'; min_size = 1024; sha256 = ''; label = '示例：产物文件检查' },
        @{ type = 'memory_dump'; label = 'DMA 缓冲区'
           region = @(
               @{ start = '0x24000000'; length = 0x1000; width = 32
                  expect = @( @{ offset = 0x0000; value = 0xDEADBEEF; mask = 0xFFFFFFFF } )
               }
               @{ start = '0x42000000'; length = 0x100; width = 32 }   # 纯留档，不参与判定
           )
        }
    )

    loop = @{
        stop_when = 'consecutive_pass:2'   # first_pass | consecutive_pass:<N> | iterations
        max_consecutive_fail = 3           # 连续失败自动停止阈值（judge fail / gate 失败 / error 都算）；0=禁用；缺省 3
    }
}
