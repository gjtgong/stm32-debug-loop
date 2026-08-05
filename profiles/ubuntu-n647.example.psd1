# 注意：此文件必须保持 UTF-8 with BOM 编码（PS 的 Import-PowerShellDataFile 解析非 ASCII 需要 BOM）
# stm32-debug-loop Ubuntu 示例 profile —— 复制为你的板子 profile 并填真实 Linux 路径（以下路径均为占位符）
@{
    target = @{
        device    = 'STM32N647'
        core      = 'cortex-m55'
        apid      = 1
        interface = 'SWD'
        gdb_port  = 61234
        serial    = ''                           # ST-LINK SN；单探头可留空
    }
    cube_programmer = '/opt/ST/STM32CubeProgrammer/bin'   # Linux 版 STM32_Programmer_CLI 所在目录
    gdb_server_exe  = ''                         # 留空走 PATH(Get-Command) 或 Linux 回退路径；也可填 /opt/.../ST-LINK_gdbserver
    gdb_exe         = ''                         # 留空走 PATH(Get-Command)；apt 装的是 arm-none-eabi-gdb
    external_loader = ''                         # 外部 NOR flash 才需要；SRAM Debug 构建留空

    serial = @{
        console_port = '/dev/ttyUSB0'            # 占位符；每次运行用 -ConsolePort 传当前串口
        baud         = 115200
    }

    project = @{
        elf                  = '/home/<user>/path/to/05_Serial_Appli.elf'   # 占位符：Linux 绝对路径
        vector_table_address = '0x34000400'
        steady_state         = ''
        build_cmd            = ''                # 可选：headless 编译命令；空 = 不编译
    }

    judgment = @{
        expected_regex = '请输入数据|回车键结束'   # 05_Serial 每 2s 打印一次
        fail_regex     = 'HardFault|ASSERT'
        capture_sec    = 15
    }

    reset = @{
        method = 'stlink_hard_reset'
    }

    evidence_check = @(
        @{ type = 'serial_regex'; expected = '请输入数据|回车键结束'; fail = 'HardFault|ASSERT'; label = '串口打印确认' }
    )

    loop = @{
        stop_when = 'consecutive_pass:2'
    }
}
