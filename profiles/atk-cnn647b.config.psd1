@{
    target = @{
        device    = 'STM32N647'
        core      = 'cortex-m55'
        apid      = 1
        interface = 'SWD'
        gdb_port  = 61234
        serial    = '52FF65067180544931500287'
    }
    cube_programmer = 'C:\ST\STM32CubeIDE_2.1.1\STM32CubeIDE\plugins\com.st.stm32cube.ide.mcu.externaltools.cubeprogrammer.win32_2.2.400.202601091506\tools\bin'
    gdb_server_exe  = 'C:\ST\STM32CubeIDE_2.1.1\STM32CubeIDE\plugins\com.st.stm32cube.ide.mcu.externaltools.stlink-gdb-server.win32_2.2.400.202601091506\tools\bin\ST-LINK_gdbserver.exe'
    gdb_exe         = 'C:\Program Files (x86)\GNU Arm Embedded Toolchain\10 2021.10\bin\arm-none-eabi-gdb.exe'
    external_loader = 'C:\Users\17764\Desktop\xmm\Software_Package\External_Loader\MX25UM25645G_ATK-CNN647B\Binary\MX25UM25645G_ATK-CNN647B_ExtMemLoader.stldr'

    serial = @{
        console_port = 'COM11'                   # CH340 USB-serial（重插后端口可能变化）
        baud         = 115200
    }

    project = @{
        elf                  = 'C:\Users\17764\Desktop\xmm\Software_Package\Projects\05_Serial\STM32CubeIDE\Appli\Debug\05_Serial_Appli.elf'
        vector_table_address = '0x34000400'
        build_cmd            = 'C:\ST\STM32CubeIDE_2.1.1\STM32CubeIDE\stm32cubeidec.exe --launcher.suppressErrors -nosplash -application org.eclipse.cdt.managedbuilder.core.headlessbuild -data C:\Users\17764\STM32CubeIDE\workspace_05serial_build -import C:\Users\17764\Desktop\xmm\Software_Package\Projects\05_Serial\STM32CubeIDE -import C:\Users\17764\Desktop\xmm\Software_Package\Projects\05_Serial\STM32CubeIDE\Appli -cleanBuild 05_Serial_Appli/Debug'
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
