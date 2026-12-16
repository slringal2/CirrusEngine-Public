param([string]$Configuration = 'Release', [switch]$SkipBuild)
$ErrorActionPreference = 'Stop'
$cirrusRoot = Split-Path $PSScriptRoot -Parent
Push-Location $cirrusRoot
try {
    if (-not $SkipBuild) {
        & cmake --preset windows
        if ($LASTEXITCODE -ne 0) { throw 'CMake configuration failed' }
        & cmake --build build --config $Configuration --parallel
        if ($LASTEXITCODE -ne 0) { throw 'Build failed' }
    }
    & ctest --test-dir build -C $Configuration --output-on-failure
    if ($LASTEXITCODE -ne 0) { throw 'CPU / HLSL checks failed' }
    $cirrusOutput = Join-Path $cirrusRoot 'captures\validation'
    New-Item -ItemType Directory -Path $cirrusOutput -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $cirrusOutput 'zero-density.clouds') -Value 'vortex 6400 12000 7000 900 4400 0 2 1.6' -Encoding ASCII
    # Generate a control texture separately so users can freely repaint the demo PNG.
    Add-Type -AssemblyName System.Drawing
    $maskPath = Join-Path $cirrusOutput 'black-mask.png'
    $bitmap = [System.Drawing.Bitmap]::new(2, 2)
    try {
        foreach ($x in 0,1) { foreach ($y in 0,1) { $bitmap.SetPixel($x,$y,[System.Drawing.Color]::Black) } }
        $bitmap.Save($maskPath, [System.Drawing.Imaging.ImageFormat]::Png)
    } finally {
        $bitmap.Dispose()
    }
    $maskFile = '"' + $maskPath + '"'
    $maskScene = @('--weather','sea','--camera','cloud-sea','--sun-elevation','17','--sun-azimuth','65','--formations','mixed')
    $seaScene = @('--weather','sea','--camera','cloud-sea','--no-texture-cloud-layers')
    $seaDayScene = $seaScene + @('--sun-elevation','30','--sun-azimuth','63')
    $seaDawnScene = $seaScene + @('--sun-elevation','2.8','--sun-azimuth','29')
    $cirrusCases = @(
        @{name='day';args=@()},
        @{name='clear';args=@('--weather','clear')},
        @{name='overcast';args=@('--weather','overcast')},
        @{name='rain';args=@('--weather','rain')},
        @{name='storm';args=@('--weather','storm')},
        @{name='sunset';args=@('--sun-elevation','5','--sun-azimuth','-12')},
        @{name='night';args=@('--sun-elevation','-10')},
        @{name='mask-base';args=$maskScene},
        @{name='mask-hole';args=$maskScene + @('--cloud-mask',$maskFile,'--cloud-mask-area','0','0','400000','400000')},
        @{name='mask-outside';args=$maskScene + @('--cloud-mask',$maskFile,'--cloud-mask-area','320000','320000','1000','500')},
        @{name='sea-cruise';args=@('--weather','sea','--camera','cloud-sea','--camera-path','cruise','--no-texture-cloud-layers','--sun-elevation','17','--sun-azimuth','65','--frames','180')},
        @{name='sea-dawn';args=$seaDawnScene},
        @{name='sea-dawn-reference';args=$seaDawnScene + @('--no-cloud-fast-march')},
        @{name='sea-dawn-flight';args=$seaDawnScene + @('--camera-path','cruise','--tile-cloud-repair','--frames','144')},
        @{name='sea-dawn-cached';args=$seaDawnScene + @('--dawn-light-cache')},
        @{name='sea-dawn-cached-flight';args=$seaDawnScene + @('--dawn-light-cache','--camera-path','cruise','--frames','144')},
        @{name='sea-dawn-cached-tile';args=$seaDawnScene + @('--dawn-light-cache','--tile-cloud-repair','--camera-path','cruise','--frames','144')},
        @{name='sea-dawn-cached-wind';args=$seaDawnScene + @('--dawn-light-cache','--fixed-dt','0.1','--frames','110')},
        @{name='sea-dawn-cached-disabled';args=$seaDawnScene + @('--dawn-light-cache','--no-light-density-grid')},
        @{name='sea-dawn-wind';args=$seaDawnScene + @('--fixed-dt','0.1','--frames','110')},
        @{name='sea-dawn-clock';args=$seaScene + @('--time','5.33','--day-seconds','600','--frames','60')},
        @{name='sea-dawn-grazing';args=$seaScene + @('--sun-elevation','1.9','--sun-azimuth','29')},
        @{name='sea-dawn-no-grid';args=$seaDawnScene + @('--no-light-density-grid')},
        @{name='sea-dawn-mask';args=$seaDawnScene + @('--cloud-mask',$maskFile,'--cloud-mask-area','0','0','400000','400000')},
        @{name='sea-dawn-inside';args=$seaDawnScene + @('--camera','inside')},
        @{name='sea-dawn-zero';args=$seaDawnScene + @('--cloud-sea-blend','0')},
        @{name='sea-zero';args=$seaDayScene + @('--cloud-sea-blend','0')},
        @{name='sea-half';args=$seaDayScene + @('--cloud-sea-blend','50')},
        @{name='sea-default';args=$seaDayScene},
        @{name='sea-transition';args=@('--weather','overcast','--transition','sea','--transition-seconds','2','--camera','cloud-sea','--frames','60','--fixed-dt','0.016666666667')},
        @{name='overview';args=@('--camera','overview')},
        @{name='inside';args=@('--camera','inside')},
        @{name='shadows-on';args=@('--camera','shadows')},
        @{name='shadows-off';args=@('--camera','shadows','--no-cloud-shadows')},
        @{name='wind-later';args=@('--fixed-dt','1','--frames','120')},
        @{name='transition-mid';args=@('--weather','clear','--transition','storm','--transition-seconds','2','--frames','60')},
        @{name='transition-end';args=@('--weather','clear','--transition','storm','--transition-seconds','2','--frames','132')},
        @{name='lightning';args=@('--weather','storm','--fixed-dt','0.25','--frames','48','--lightning-at','12')},
        @{name='lightning-off';args=@('--weather','storm','--fixed-dt','0.25','--frames','48','--lightning-at','12','--no-lightning')},
        @{name='night-lightning';args=@('--weather','storm','--sun-elevation','-10','--lightning-at','0.8')},
        @{name='rain-off';args=@('--weather','rain','--no-rain')},
        @{name='rain-particles';args=@('--weather','rain','--debug-view','22')},
        @{name='rain-above-clouds';args=@('--weather','rain','--camera','overview')},
        @{name='rain-low';args=@('--weather','rain','--width','1001','--height','563','--quality','low')},
        @{name='demo-storm';args=@('--weather','clear','--weather-demo','--fixed-dt','0.5','--frames','64')},
        @{name='demo-clearing';args=@('--weather','clear','--weather-demo','--fixed-dt','0.5','--frames','96')},
        @{name='odd-low';args=@('--width','1001','--height','563','--quality','low')},
        @{name='ultra';args=@('--width','1001','--height','563','--quality','ultra')},
        @{name='hud';args=@()},
        @{name='perlin-worley';args=@('--debug-view','7')},
        @{name='worley-detail';args=@('--debug-view','8')},
        @{name='full-lighting';args=@('--full-cloud-lighting')},
        @{name='checker-off';args=@('--no-checkerboard')},
        @{name='cloud-full';args=@('--cloud-buffer','full','--width','1001','--height','563','--quality','low')},
        @{name='cloud-half';args=@('--cloud-buffer','half','--width','1001','--height','563','--quality','ultra')},
        @{name='cloud-quarter';args=@('--cloud-buffer','quarter','--width','1001','--height','563')},
        @{name='checker-pan';args=@('--camera-path','pan','--fixed-dt','0.033333333333','--frames','120')},
        @{name='checker-cut';args=@('--camera-path','cut','--frames','120')},
        @{name='checker-after-cut';args=@('--camera-path','cut','--frames','121')},
        @{name='checker-mask';args=@('--debug-view','23')},
        @{name='cloud-placement';args=@('--weather','partly','--debug-view','26')},
        @{name='cloud-shadow-depth';args=@('--weather','partly','--debug-view','28')},
        @{name='formation-none';args=@('--formations','none','--camera','formations','--weather','overcast')},
        @{name='formation-towers';args=@('--formations','towers','--camera','formations','--weather','overcast')},
        @{name='formation-vortex';args=@('--formations','vortex','--camera','vortex','--weather','overcast')},
        @{name='formation-mixed';args=@('--formations','mixed','--camera','formations','--weather','overcast')},
        @{name='formation-custom';args=@('--formation-file','config/formations.clouds','--camera','formations','--weather','overcast')},
        @{name='formation-zero';args=@('--formations','mixed','--formation-strength','0','--camera','formations','--weather','overcast')},
        @{name='formation-density-zero';args=@('--formation-file','captures/validation/zero-density.clouds','--camera','formations','--weather','overcast')},
        @{name='formation-large';args=@('--formations','mixed','--formation-scale','1.6','--camera','formations','--weather','overcast')},
        @{name='formation-reverse';args=@('--formations','vortex','--formation-speed','-2','--camera','vortex','--weather','overcast')},
        @{name='formation-reference';args=@('--formations','mixed','--no-checkerboard','--camera','formations','--weather','overcast')},
        @{name='tower-close';args=@('--formations','towers','--camera','tower-close','--weather','overcast')},
        @{name='tower-side';args=@('--formations','towers','--camera','tower-side','--weather','overcast')},
        @{name='tower-inside';args=@('--formations','towers','--camera','tower-inside','--weather','overcast')},
        @{name='tower-close-full';args=@('--formations','towers','--camera','tower-close','--weather','overcast','--cloud-buffer','full','--no-checkerboard')},
        @{name='tower-frontlit';args=@('--formations','towers','--camera','tower-close','--weather','overcast','--sun-azimuth','150')},
        @{name='tower-sunset';args=@('--formations','mixed','--camera','formations','--weather','overcast','--sun-elevation','5')},
        @{name='tower-control-x';args=@('--debug-view','24','--texture-axis','x','--texture-slice','0.5','--no-clouds')},
        @{name='tower-control-y';args=@('--debug-view','24','--texture-axis','y','--texture-slice','0.5','--no-clouds')},
        @{name='tower-control-z';args=@('--debug-view','24','--texture-axis','z','--texture-slice','0.5','--no-clouds')},
        @{name='tower-warp-x';args=@('--debug-view','25','--texture-axis','x','--texture-slice','0.5','--no-clouds')},
        @{name='tower-warp-y';args=@('--debug-view','25','--texture-axis','y','--texture-slice','0.5','--no-clouds')},
        @{name='tower-warp-z';args=@('--debug-view','25','--texture-axis','z','--texture-slice','0.5','--no-clouds')},
        @{name='tower-orbit';args=@('--formations','mixed','--camera','tower-close','--camera-path','tower-orbit','--weather','overcast','--fixed-dt','0.033333333333','--frames','120')},
        @{name='formation-off';args=@('--formations','mixed','--no-clouds')},
        @{name='clouds-off';args=@('--no-clouds')},
        @{name='world-day';args=@('--camera','walk','--time','16.4')},
        @{name='world-night';args=@('--camera','walk','--time','0.5')},
        @{name='world-day-wrap';args=@('--camera','walk','--time','23','--day-seconds','8','--fixed-dt','0.06','--frames','40')},
        @{name='walk-before';args=@('--camera-path','walk','--spawn','10','123','--frames','12')},
        @{name='walk-crossing';args=@('--camera-path','walk','--spawn','10','123','--frames','90','--fixed-dt','0.10')},
        @{name='world-distant';args=@('--camera','walk','--spawn','250000','180000','--time','15')},
        @{name='river-mask';args=@('--camera','walk','--time','16.4','--debug-view','31')},
        @{name='river-mask-distant';args=@('--camera','walk','--spawn','250000','180000','--debug-view','31','--no-vegetation')},
        @{name='river-walk';args=@('--camera-path','walk','--spawn','12','-16','--look','90','-10','--frames','75','--fixed-dt','0.10')},
        @{name='river-spawn';args=@('--spawn','35','-16','--look','79','-11','--no-vegetation')},
        @{name='pbr-metallic';args=@('--model','tests/pbr-panel.gltf','--time','15','--debug-view','29')},
        @{name='pbr-roughness';args=@('--model','tests/pbr-panel.gltf','--time','15','--debug-view','21')}
    )
    $cirrusReports = @{}
    foreach ($cirrusCase in $cirrusCases) {
        $cirrusFile = Join-Path $cirrusOutput ($cirrusCase.name+'.png')
        $cirrusArgs = @('--headless','--capture',('"'+$cirrusFile+'"'),'--width','1600','--height','900','--quality','high','--frames','48','--debug-layer')
        if ($cirrusCase.name -ne 'hud') { $cirrusArgs += '--no-ui' }
        $cirrusArgs += $cirrusCase.args
        $cirrusProcess = Start-Process -FilePath (Join-Path $cirrusRoot "build\$Configuration\CirrusEngine.exe") -ArgumentList $cirrusArgs -WindowStyle Hidden -PassThru -Wait
        if ($cirrusProcess.ExitCode -ne 0) { throw ('GPU case failed: '+$cirrusCase.name+'; see logs/cirrus.log') }
        $cirrusReport = Get-Content ([IO.Path]::ChangeExtension($cirrusFile,'.json')) -Raw | ConvertFrom-Json
        if ($cirrusReport.nonfinite_samples -ne 0) { throw ('Non-finite GPU values: '+$cirrusCase.name) }
        if ($cirrusReport.cloud_transmittance.min -lt 0 -or $cirrusReport.cloud_transmittance.max -gt 1.0001) { throw 'Invalid cloud transmittance' }
        if ($cirrusReport.gpu_timing_samples -eq 0) { throw ('No GPU timings: '+$cirrusCase.name) }
        $cirrusReconstruction = $cirrusReport.cloud_reconstruction
        $cirrusPixels = $cirrusReconstruction.logical_size[0] * $cirrusReconstruction.logical_size[1]
        if ($cirrusReconstruction.traced_pixels + $cirrusReconstruction.history_pixels + $cirrusReconstruction.analytical_clear_pixels -ne $cirrusPixels) { throw ('Incomplete cloud reconstruction: '+$cirrusCase.name) }
        if ($cirrusReconstruction.active) {
            if ($cirrusReconstruction.raw_allocation[0] -ne [Math]::Ceiling($cirrusReconstruction.logical_size[0]/2.0)) { throw 'Checkerboard raw buffer was not packed' }
            # CloudCS maps four phases to a 2x2 tile. Odd dimensions leave fewer samples at the edges.
            if ($cirrusReconstruction.phases -eq 4) {
                $phaseX = $cirrusReconstruction.parity -band 1
                $phaseY = $cirrusReconstruction.parity -shr 1
                $columns = [Math]::Ceiling(($cirrusReconstruction.logical_size[0] - $phaseX) / 2.0)
                $rows = [Math]::Ceiling(($cirrusReconstruction.logical_size[1] - $phaseY) / 2.0)
                $cirrusParityCount = $columns * $rows
            } else {
                $cirrusParityCount = [Math]::Floor(($cirrusPixels + 1 - $cirrusReconstruction.parity) / 2.0)
            }
            if ($cirrusReconstruction.traced_pixels - $cirrusReconstruction.repair_pixels -ne $cirrusParityCount) {
                throw ('Incorrect checkerboard phase coverage: '+$cirrusCase.name)
            }
        }
        $cirrusReports[$cirrusCase.name] = $cirrusReport
        Write-Host ('PASS {0,-17} GPU {1,6:N2} ms' -f $cirrusCase.name,$cirrusReport.gpu_frame_ms)
    }
    $maskBase = $cirrusReports['mask-base']
    $maskHole = $cirrusReports['mask-hole']
    $maskOutside = $cirrusReports['mask-outside']
    if ($maskBase.cloud_mask.enabled -or !$maskHole.cloud_mask.enabled -or !$maskOutside.cloud_mask.enabled -or
        $maskBase.cloud_transmittance.min -gt 0.9 -or $maskHole.cloud_transmittance.min -lt 0.999 -or
        $maskHole.shadow_transmittance.min -lt 0.999) {
        throw 'Black cloud mask must remove volumes, formations, high layers and their shadows'
    }
    if ([Math]::Abs($maskOutside.cloud_transmittance.mean - $maskBase.cloud_transmittance.mean) -gt 0.00001 -or
        [Math]::Abs($maskOutside.shadow_transmittance.mean - $maskBase.shadow_transmittance.mean) -gt 0.00001) {
        throw 'Cloud mask must not repeat or clamp beyond its world rectangle'
    }

    $seaFlight = $cirrusReports['sea-cruise']
    $seaDawn = $cirrusReports['sea-dawn']
    $dawnReference = $cirrusReports['sea-dawn-reference']
    $dawnFlight = $cirrusReports['sea-dawn-flight']
    $dawnMasked = $cirrusReports['sea-dawn-mask']
    $dawnInside = $cirrusReports['sea-dawn-inside']
    if (!$seaDawn.cloud_optimization.dawn_sea_active -or !$dawnFlight.cloud_optimization.dawn_sea_active -or
        $dawnReference.cloud_optimization.dawn_sea_active -or $seaFlight.cloud_optimization.dawn_sea_active -or
        $dawnMasked.cloud_optimization.dawn_sea_active -or $dawnInside.cloud_optimization.dawn_sea_active -or
        !$dawnInside.near_cloud_voxels.active -or $dawnMasked.cloud_transmittance.min -lt 0.999) {
        throw 'Dawn shader selection ignored the light, mask, reference setting or near volume'
    }
    # The shader also works without the atlas. Require both gates at 2.8 degrees,
    # and keep direct lighting below the minimum angle or with the atlas disabled.
    foreach ($entry in @('sea-dawn','sea-dawn-flight','sea-dawn-clock')) {
        $opt = $cirrusReports[$entry].cloud_optimization
        if (!$opt.dawn_light_grid_active -or !$opt.horizon_light_grid_active -or
            $opt.horizon_density_updates -lt 1 -or $opt.horizon_light_updates -lt 1) {
            throw ('Missing dawn optical depths in ' + $entry)
        }
    }
    foreach ($entry in @('sea-dawn-grazing','sea-dawn-no-grid')) {
        $opt = $cirrusReports[$entry].cloud_optimization
        if (!$opt.dawn_sea_active -or $opt.light_density_grid_active -or
            $opt.dawn_light_grid_active -or $opt.horizon_light_updates -ne 0) {
            throw ('Invalid dawn grid fallback in ' + $entry)
        }
    }
    foreach ($entry in @('sea-dawn-reference','sea-cruise','sea-dawn-mask','sea-dawn-inside')) {
        if ($cirrusReports[$entry].cloud_optimization.dawn_light_grid_active) {
            throw ('Dawn grid should be disabled in ' + $entry)
        }
    }
    # Cruise crosses a local snap boundary. A change in sun direction alone
    # updates the optical depths without recomputing the underlying density.
    $flightGrid = $dawnFlight.cloud_optimization
    $clockGrid = $cirrusReports['sea-dawn-clock'].cloud_optimization
    $windGrid = $cirrusReports['sea-dawn-wind'].cloud_optimization
    # The cruise passes through signed zero once in X and crosses one real
    # boundary in Z. Only the latter needs a local rebuild. Wind exceeds 160 m.
    if ($flightGrid.horizon_density_updates -ne 1 -or $flightGrid.light_density_grid_updates -ne 2 -or
        $flightGrid.horizon_light_updates -ne 1 -or $flightGrid.integrated_light_updates -ne 2 -or
        $windGrid.horizon_density_updates -lt 2 -or $windGrid.horizon_light_updates -lt 2 -or
        $clockGrid.horizon_light_updates -le $clockGrid.horizon_density_updates) {
        throw 'Dawn grid invalidation did not separate local motion, density and sunlight'
    }
    if ($dawnFlight.cloud_reconstruction.repair_mode -ne 'tile' -or
        $dawnFlight.cloud_reconstruction.full_refresh_frames -ne 1 -or
        $dawnFlight.cloud_reconstruction.history_pixels -le 0 -or $dawnFlight.cloud_reconstruction.repair_pixels -le 0) {
        throw 'Dawn flight lost its checkerboard history or tile repair'
    }
    if ($seaDawn.cloud_optimization.sun_ray_max_steps -ne $dawnReference.cloud_optimization.sun_ray_max_steps -or
        [Math]::Abs($seaDawn.cloud_transmittance.mean - $dawnReference.cloud_transmittance.mean) -gt 0.00001 -or
        [Math]::Abs($seaDawn.shadow_transmittance.mean - $dawnReference.shadow_transmittance.mean) -gt 0.00001) {
        throw 'Dawn specialization changed the solar sample budget or transmittance'
    }
    # Keep both repair implementations on the same density path. The cruise
    # crosses the local boundary once. Horizontal wind requires a full rebuild.
    $cachedFlight = $cirrusReports['sea-dawn-cached-flight']
    $cachedTile = $cirrusReports['sea-dawn-cached-tile']
    $cachedWind = $cirrusReports['sea-dawn-cached-wind'].cloud_optimization
    $disabledCache = $cirrusReports['sea-dawn-cached-disabled'].cloud_optimization
    if ($seaDawn.cloud_optimization.dawn_light_cache_active -or
        !$disabledCache.dawn_light_cache_requested -or $disabledCache.dawn_light_cache_active -or
        $disabledCache.dawn_cache_updates -ne 0 -or
        !$cirrusReports['sea-dawn-cached'].cloud_optimization.dawn_light_cache_active -or
        $cachedWind.dawn_cache_updates -ne 2 -or $cachedWind.dawn_cache_scrolls -ne 0) {
        throw 'Invalid dawn density cache activation or wind refresh'
    }
    foreach ($report in @($cachedFlight, $cachedTile)) {
        if (!$report.cloud_optimization.dawn_light_cache_active -or
            $report.cloud_optimization.dawn_cache_updates -ne 2 -or
            $report.cloud_optimization.dawn_cache_scrolls -ne 1 -or
            $report.cloud_reconstruction.full_refresh_frames -ne 1 -or
            $report.cloud_reconstruction.repair_pixels -lt 1 -or
            $report.cloud_reconstruction.phases -ne 4 -or
            [Math]::Abs($report.cloud_transmittance.mean - $dawnFlight.cloud_transmittance.mean) -gt 0.002) {
            throw 'Dawn cache lost visibility, checkerboard coverage or the scrolling update'
        }
    }
    if ($cachedFlight.cloud_reconstruction.repair_mode -ne 'packed' -or
        $cachedTile.cloud_reconstruction.repair_mode -ne 'tile' -or
        (Get-FileHash -LiteralPath (Join-Path $cirrusOutput 'sea-dawn-cached-flight.png')).Hash -ne
        (Get-FileHash -LiteralPath (Join-Path $cirrusOutput 'sea-dawn-cached-tile.png')).Hash) {
        throw 'Packed and tile repair disagree on the cached dawn frame'
    }
    # Transmittance alone will not catch over-darkening from sun-depth interpolation.
    # Sample RGB on a sparse lattice independent of the four checkerboard phases.
    function Assert-DawnColorAgreement([string]$firstFile, [string]$secondFile) {
        $dawnBitmaps = @()
        try {
            foreach ($file in @($firstFile,$secondFile)) {
                $dawnBitmaps += [System.Drawing.Bitmap]::new((Join-Path $cirrusOutput $file))
            }
            $rgbError = 0.0
            $channels = 0
            for ($y = 3; $y -lt $dawnBitmaps[0].Height; $y += 7) {
                for ($x = 3; $x -lt $dawnBitmaps[0].Width; $x += 7) {
                    $a = $dawnBitmaps[0].GetPixel($x,$y)
                    $b = $dawnBitmaps[1].GetPixel($x,$y)
                    $rgbError += [Math]::Abs([int]$a.R - $b.R) + [Math]::Abs([int]$a.G - $b.G) + [Math]::Abs([int]$a.B - $b.B)
                    $channels += 3
                }
            }
            if ($rgbError / $channels -gt 1.0) {
                throw ("Dawn RGB error above 1/255 in $secondFile (" + ($rgbError / $channels) + ')')
            }
        } finally {
            foreach ($bitmap in $dawnBitmaps) { $bitmap.Dispose() }
        }
    }
    Assert-DawnColorAgreement 'sea-dawn.png' 'sea-dawn-reference.png'
    Assert-DawnColorAgreement 'sea-dawn.png' 'sea-dawn-cached.png'
    Assert-DawnColorAgreement 'sea-dawn-flight.png' 'sea-dawn-cached-flight.png'
    if ($seaFlight.cloud_settings.deck_daylight -ne 1 -or $seaDawn.cloud_settings.deck_daylight -ne 0 -or
        $cirrusReports['cloud-half'].cloud_settings.deck_daylight -ne 0) {
        throw 'Cloud sea daylight must be present by day and absent at dawn and in other weather'
    }
    if ($seaFlight.cloud_settings.horizontal_size -ne 2 -or $seaDawn.cloud_settings.horizontal_size -ne 1 -or
        $cirrusReports['cloud-half'].cloud_settings.horizontal_size -ne 1 -or
        $seaFlight.cloud_settings.edge_detail -ne 1 -or $seaFlight.cloud_settings.overridden) {
        throw 'Classic cloud sea must widen by day while preserving dawn and other weather'
    }
    $dayImages = foreach ($entry in @('sea-zero','sea-half','sea-default')) {
        $settings = $cirrusReports[$entry].cloud_settings
        $expected = @{'sea-zero'=0; 'sea-half'=50; 'sea-default'=100}[$entry]
        if ($settings.sea_blend_percent -ne $expected -or $settings.horizontal_size -ne (1 + $expected / 100.0) -or
            $settings.overridden -ne ($entry -ne 'sea-default')) {
            throw ('Incorrect cloud sea blend or width for ' + $entry)
        }
        (Get-FileHash -LiteralPath (Join-Path $cirrusOutput ($entry + '.png'))).Hash
    }
    if (($dayImages | Sort-Object -Unique).Count -ne 3) {
        throw 'Daytime cloud sea blends should render three distinct views'
    }
    if ($cirrusReports['sea-dawn-zero'].cloud_settings.sea_blend_percent -ne 0 -or
        (Get-FileHash -LiteralPath (Join-Path $cirrusOutput 'sea-dawn-zero.png')).Hash -ne
        (Get-FileHash -LiteralPath (Join-Path $cirrusOutput 'sea-dawn.png')).Hash) {
        throw 'The cloud sea slider changed the dawn image'
    }
    if ($seaFlight.cloud_settings.deck -ne 1 -or $seaDawn.cloud_settings.deck -ne 1 -or
        $seaFlight.cloud_transmittance.mean -gt 0.5 -or $seaDawn.cloud_transmittance.mean -gt 0.6) {
        throw 'Cloud sea lost its connected deck'
    }
    if ($seaFlight.camera_position_m[2] -le -1000 -or $seaFlight.cloud_reconstruction.full_refresh_frames -ne 1 -or
        $seaFlight.cloud_reconstruction.phases -ne 4 -or $seaFlight.cloud_reconstruction.history_pixels -le 0) {
        throw 'Cloud sea flight stalled or dropped its checkerboard history'
    }
    if ([Math]::Abs($cirrusReports['sea-transition'].cloud_settings.deck - 0.5) -gt 0.01) {
        throw 'Cloud sea transition did not blend the deck'
    }
    if ($cirrusReports['shadows-off'].shadow_transmittance.min -lt 0.999) { throw 'Disabled cloud shadow map is not fully lit' }
    if ($cirrusReports['shadows-on'].shadow_transmittance.min -gt 0.9) { throw 'Cloud shadow map has no meaningful shadow' }
    if ($cirrusReports['wind-later'].wind_offset_m[0] -lt 1000) { throw 'Wind advection did not advance' }
    if ([Math]::Abs($cirrusReports['transition-mid'].weather_state.transition_progress-0.5) -gt 0.01) { throw 'Transition midpoint timing is wrong' }
    if ([Math]::Abs($cirrusReports['transition-end'].weather_state.rain-1) -gt 0.001) { throw 'Storm transition did not complete' }
    if ($cirrusReports['rain'].rain_opacity.mean -le 0.00001) { throw 'Rain particles did not draw' }
    if ($cirrusReports['rain-off'].rain_opacity.max -ne 0) { throw 'Disabled rain did not clear the particle buffer' }
    if ($cirrusReports['rain-above-clouds'].rain_opacity.max -ne 0) { throw 'Rain appeared above the cloud base' }
    if ($cirrusReports['lightning'].lightning.strength -lt 0.9 -or $cirrusReports['lightning-off'].lightning.strength -ne 0) { throw 'Lightning toggle did not affect illumination' }
    if ($cirrusReports['demo-storm'].weather_state.rain -lt 0.99) { throw 'Demo did not reach a thunderstorm' }
    if ($cirrusReports['demo-clearing'].weather_state.rain -gt 0.001 -or $cirrusReports['demo-clearing'].weather_effects.wetness -lt 0.3) { throw 'Clearing weather did not preserve wet ground' }
    if ($cirrusReports['day'].cloud_optimization.atmosphere_updates -ne 1) { throw 'Stable atmosphere LUT was not cached' }
    if ($cirrusReports['day'].cloud_optimization.shadow_updates -gt 14 -or -not $cirrusReports['day'].cloud_optimization.lighting_reuse) { throw 'Stable cloud lighting was not reused' }
    if ($cirrusReports['full-lighting'].cloud_optimization.shadow_updates -ne $cirrusReports['full-lighting'].frames -or $cirrusReports['full-lighting'].cloud_optimization.lighting_reuse) { throw 'Full-lighting reference mode did not refresh every frame' }
    if ($cirrusReports['transition-mid'].cloud_optimization.shadow_updates -lt ($cirrusReports['transition-mid'].frames-1) -or $cirrusReports['transition-mid'].cloud_optimization.atmosphere_updates -lt 2) { throw 'Weather transitions did not invalidate the lighting caches' }
    if ($cirrusReports['clouds-off'].shadow_transmittance.min -lt 0.999) { throw 'Disabling clouds did not clear their shadows' }
    $cirrusDay = $cirrusReports['day'].cloud_reconstruction
    if (-not $cirrusDay.active -or $cirrusDay.full_refresh_frames -ne 1 -or $cirrusDay.history_pixels -lt 50000) { throw 'Stable clouds did not reuse their history' }
    if ($cirrusReports['checker-off'].cloud_reconstruction.enabled -or $cirrusReports['checker-off'].cloud_reconstruction.raw_allocation[0] -ne 800) { throw 'Full-grid reference mode is broken' }
    if (-not $cirrusReports['checker-cut'].cloud_reconstruction.full_refresh -or $cirrusReports['checker-cut'].cloud_reconstruction.full_refresh_frames -ne 2) { throw 'Camera cut retained stale cloud history' }
    if (-not $cirrusReports['checker-after-cut'].cloud_reconstruction.active) { throw 'Checkerboard did not resume after the camera cut' }
    if (-not $cirrusReports['lightning'].cloud_reconstruction.full_refresh) { throw 'Lightning did not refresh all cloud pixels' }
    if ($cirrusReports['cloud-full'].cloud_reconstruction.logical_size[0] -ne 1001 -or $cirrusReports['cloud-half'].cloud_reconstruction.logical_size[0] -ne 501 -or $cirrusReports['cloud-quarter'].cloud_reconstruction.logical_size[0] -ne 251) { throw 'Cloud buffer override ignored the requested resolution' }
    if ($cirrusReports['formation-mixed'].formations.count -ne 2 -or $cirrusReports['formation-custom'].formations.count -ne 2 -or $cirrusReports['formation-custom'].formations.mode -ne 'custom') { throw 'Independent cloud regions did not load' }
    if ($cirrusReports['formation-towers'].formations.top_m -lt 10000 -or $cirrusReports['formation-large'].formations.top_m -lt 15000) { throw 'Tall clouds were clipped to the background cloud layer' }
    if ($cirrusReports['formation-zero'].formations.count -ne 0 -or $cirrusReports['formation-zero'].formations.top_m -ne $cirrusReports['formation-none'].formations.top_m) { throw 'Zero strength did not restore the ordinary cloud layer' }
    if ($cirrusReports['formation-reverse'].formations.phase_seconds -ge 0) { throw 'Reverse vortex rotation did not advance backwards' }
    if ($cirrusReports['formation-density-zero'].formations.top_m -ne $cirrusReports['formation-none'].formations.top_m -or $cirrusReports['formation-density-zero'].cloud_transmittance.mean -ne $cirrusReports['formation-none'].cloud_transmittance.mean) { throw 'Zero-density region still affected the cloud sea' }
    if ($cirrusReports['formation-off'].cloud_transmittance.min -lt 0.999 -or $cirrusReports['formation-off'].shadow_transmittance.min -lt 0.999) { throw 'Cloud disable left local formations visible' }
    $cirrusDaylight = $cirrusReports['world-day']
    $cirrusNight = $cirrusReports['world-night']
    if ($cirrusDaylight.world.trees -eq 0 -or $cirrusDaylight.world.grass_tufts -eq 0 -or
        $cirrusDaylight.world.ferns -eq 0 -or $cirrusDaylight.world.bank_rocks -eq 0 -or
        -not $cirrusDaylight.world.near_shadow) {
        throw 'Walkable scene is missing vegetation or its local shadow pass'
    }
    $cirrusGrass = $cirrusDaylight.world.grass_lods
    if ($cirrusGrass.Count -ne 3 -or $cirrusGrass[0] -lt 8000 -or $cirrusGrass[1] -lt 10000 -or
        $cirrusGrass[2] -lt 25000 -or
        $cirrusDaylight.world.grass_tufts -ne ($cirrusGrass[0] + $cirrusGrass[1] + $cirrusGrass[2]) -or
        ($cirrusGrass -join ',') -ne ($cirrusNight.world.grass_lods -join ',')) {
        throw 'The meadow density levels were incomplete or the grass moved as solar time changed'
    }
    if ($cirrusDaylight.sun_elevation -le 0 -or $cirrusNight.sun_elevation -ge 0 -or $cirrusNight.world.near_shadow) {
        throw 'Solar altitude and shadow state do not distinguish day from night'
    }
    if ([Math]::Abs($cirrusReports['world-day-wrap'].solar_hour - 6.2) -gt 0.002) {
        throw 'Solar time did not advance through midnight'
    }
    $cirrusBeforeWalk = $cirrusReports['walk-before']
    $cirrusAfterWalk = $cirrusReports['walk-crossing']
    if ($cirrusBeforeWalk.camera_position_m[2] -ge 128 -or $cirrusAfterWalk.camera_position_m[2] -lt 150 -or
        $cirrusAfterWalk.world.tiles_built -le $cirrusBeforeWalk.world.tiles_built -or
        [Math]::Abs($cirrusAfterWalk.world.eye_height_m - 1.68) -gt 0.001) {
        throw 'Walking did not cross the streaming boundary at a stable eye height'
    }
    $cirrusDistantWorld = $cirrusReports['world-distant']
    if ($cirrusDistantWorld.world.active_tiles -lt 80 -or $cirrusDistantWorld.cloud_transmittance.min -ge 0.999) {
        throw 'The world or local atmosphere was missing at the distant spawn'
    }
    $cirrusRiverWalk = $cirrusReports['river-walk']
    $cirrusRiverSpawn = $cirrusReports['river-spawn']
    if ($cirrusRiverWalk.camera_position_m[0] -lt 18 -or $cirrusRiverWalk.camera_position_m[0] -gt 25 -or
        $cirrusRiverWalk.world.ground_m -lt 123.0 -or [Math]::Abs($cirrusRiverWalk.world.eye_height_m - 1.68) -gt 0.001) {
        throw 'Walking did not reach and stop in the shallows'
    }
    if ([Math]::Abs($cirrusRiverSpawn.camera_position_m[0] - 35) -lt 5 -or
        $cirrusRiverSpawn.world.ground_m -lt 123.0 -or $cirrusRiverSpawn.world.trees -ne 0 -or
        $cirrusRiverSpawn.world.grass_tufts -ne 0 -or $cirrusRiverSpawn.world.bank_rocks -eq 0) {
        throw 'Spawning in the river did not find a bank, or vegetation disabling affected the rocks'
    }
    Add-Type -AssemblyName System.Drawing
    foreach ($cirrusViewName in @('river-mask','river-mask-distant')) {
        $cirrusWater = [System.Drawing.Bitmap]::new((Join-Path $cirrusOutput ($cirrusViewName+'.png')))
        try {
            $cirrusWetPixels = 0
            $cirrusTestedPixels = 0
            for ($cirrusY=4; $cirrusY -lt $cirrusWater.Height; $cirrusY+=8) {
                for ($cirrusX=4; $cirrusX -lt $cirrusWater.Width; $cirrusX+=8) {
                    if ($cirrusWater.GetPixel($cirrusX,$cirrusY).R -gt 200) { $cirrusWetPixels++ }
                    $cirrusTestedPixels++
                }
            }
            $cirrusFraction = $cirrusWetPixels / $cirrusTestedPixels
            if (($cirrusViewName -eq 'river-mask' -and ($cirrusFraction -lt 0.02 -or $cirrusFraction -gt 0.35)) -or
                ($cirrusViewName -eq 'river-mask-distant' -and $cirrusWetPixels -ne 0)) {
                throw "River failed the terrain depth test: $cirrusViewName"
            }
        } finally { $cirrusWater.Dispose() }
    }
    foreach ($cirrusChannel in @('metallic','roughness')) {
        $cirrusMaterialReport = $cirrusReports["pbr-$cirrusChannel"]
        if ($cirrusMaterialReport.world.model_primitives -ne 1) { throw 'The glTF mesh did not load' }
        $cirrusView = [System.Drawing.Bitmap]::new((Join-Path $cirrusOutput "pbr-$cirrusChannel.png"))
        try {
            $cirrusLeft = $cirrusView.GetPixel(700,450).R
            $cirrusRight = $cirrusView.GetPixel(900,450).R
            if ($cirrusChannel -eq 'metallic' -and ($cirrusLeft -ne 255 -or $cirrusRight -ne 0)) {
                throw 'glTF metallic texture blue channel was not drawn'
            }
            if ($cirrusChannel -eq 'roughness' -and ($cirrusLeft -ne 60 -or $cirrusRight -ne 204)) {
                throw 'glTF roughness texture green channel was not drawn'
            }
        } finally { $cirrusView.Dispose() }
    }
    $cirrusPlacement = [System.Drawing.Bitmap]::new((Join-Path $cirrusOutput 'cloud-placement.png'))
    $cirrusShadowDepth = [System.Drawing.Bitmap]::new((Join-Path $cirrusOutput 'cloud-shadow-depth.png'))
    try {
        $cirrusChannelDifference = 0
        $cirrusOccluders = 0
        $cirrusOpenSky = 0
        for ($cirrusY=32; $cirrusY -lt $cirrusPlacement.Height-32; $cirrusY+=16) {
            for ($cirrusX=400; $cirrusX -lt $cirrusPlacement.Width-400; $cirrusX+=16) {
                $cirrusPixel = $cirrusPlacement.GetPixel($cirrusX,$cirrusY)
                if ([Math]::Abs([int]$cirrusPixel.R-[int]$cirrusPixel.G) -gt 12) { ++$cirrusChannelDifference }
                $cirrusDepth = $cirrusShadowDepth.GetPixel($cirrusX,$cirrusY).R
                if ($cirrusDepth -lt 230) { ++$cirrusOccluders }
                if ($cirrusDepth -eq 255) { ++$cirrusOpenSky }
            }
        }
        if ($cirrusChannelDifference -lt 100) { throw 'The two cloud placement channels are missing or identical' }
        if ($cirrusOccluders -lt 100 -or $cirrusOpenSky -lt 100) { throw 'Cloud shadow depth has no occluder or open sky samples' }
    } finally { $cirrusPlacement.Dispose(); $cirrusShadowDepth.Dispose() }
    foreach ($cirrusVolume in @('control','warp')) {
      foreach ($cirrusAxis in @('x','y','z')) {
        $cirrusVolumeView = [System.Drawing.Bitmap]::new((Join-Path $cirrusOutput ("tower-$cirrusVolume-$cirrusAxis.png")))
        try {
            $cirrusWhiteSamples = 0
            for ($cirrusY=0; $cirrusY -lt $cirrusVolumeView.Height; $cirrusY+=8) {
                for ($cirrusX=0; $cirrusX -lt $cirrusVolumeView.Width; $cirrusX+=8) {
                    if ($cirrusVolumeView.GetPixel($cirrusX,$cirrusY).R -gt 180) { ++$cirrusWhiteSamples }
                }
            }
            if ($cirrusWhiteSamples -lt 100) { throw "3D $cirrusVolume texture is empty or unbound on axis $cirrusAxis" }
        } finally { $cirrusVolumeView.Dispose() }
      }
    }
    $cirrusOn = [System.Drawing.Bitmap]::new((Join-Path $cirrusOutput 'shadows-on.png'))
    $cirrusOff = [System.Drawing.Bitmap]::new((Join-Path $cirrusOutput 'shadows-off.png'))
    try {
        $cirrusDelta = 0.0; $cirrusSigned = 0.0; $cirrusCount = 0
        for ($cirrusY=[int]($cirrusOn.Height*0.55); $cirrusY -lt $cirrusOn.Height; $cirrusY+=8) {
            for ($cirrusX=0; $cirrusX -lt $cirrusOn.Width; $cirrusX+=8) {
                $cirrusA = $cirrusOn.GetPixel($cirrusX,$cirrusY); $cirrusB = $cirrusOff.GetPixel($cirrusX,$cirrusY)
                $cirrusDifference = (0.2126*($cirrusB.R-$cirrusA.R)+0.7152*($cirrusB.G-$cirrusA.G)+0.0722*($cirrusB.B-$cirrusA.B))
                $cirrusSigned += $cirrusDifference; $cirrusDelta += [Math]::Abs($cirrusDifference); $cirrusCount++
            }
        }
        $cirrusDelta /= $cirrusCount; $cirrusSigned /= $cirrusCount
        if ($cirrusDelta -lt 2 -or $cirrusSigned -lt 1) { throw 'Cloud shadows have no visible ground-lighting effect' }
    } finally { $cirrusOn.Dispose(); $cirrusOff.Dispose() }
    $cirrusSummary = [ordered]@{gpu_cases=$cirrusCases.Count;ground_shadow_mean_absolute_delta_255=$cirrusDelta;ground_shadow_mean_darkening_255=$cirrusSigned;reports=$cirrusReports}
    $cirrusSummary | ConvertTo-Json -Depth 10 | Set-Content (Join-Path $cirrusOutput 'summary.json') -Encoding UTF8
    Write-Host ('PASS visible ground cloud shadow: mean difference {0:N2}/255' -f $cirrusDelta)
    Write-Host ('All checks passed. Captures: '+$cirrusOutput)
} finally { Pop-Location }
