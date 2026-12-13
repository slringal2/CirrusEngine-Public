@echo off
call "%~dp0cloud-sea.cmd" --cloud-mask "%~dp0assets\clouds\clearing.png" --cloud-mask-area -950 5100 9400 7300 --sun-elevation 30 --sun-azimuth 63 %*
