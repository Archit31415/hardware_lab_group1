@echo off
rem Opens RV32 Console. The app connects to the board and loads the calculator
rem firmware by itself. Needs fpga\out\calc.bit and nn_demo.bit (make bit-<name>).
start "" "%~dp0dist\RV32 Console.exe"
