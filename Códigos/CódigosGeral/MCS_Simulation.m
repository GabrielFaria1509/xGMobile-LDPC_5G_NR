%% 5G NR LDPC Encoding Latency & Cache Footprint Benchmark under Dynamic MCS Adaptation
% Structured according to the reference Monte Carlo pseudocode:
%   - Loops: s (Nseeds) -> ch (scenarios) -> a (algorithms) -> f (Nframes) -> j (TBs)
%   - 4D Tensor: tempo(a, ch, s, f)
%   - Cache footprint tracking: bytes per cached (BG, Zc) entry and cumulative cache size (in MB)
%   - Cumulative running average: cumsum(tempo, 4) ./ (1:Nframes)
%   - Cross-seed aggregation with 95% Student-t Confidence Intervals (CI)

clear; clc; close all;

% Automatically add all project subfolders to the MATLAB path
addpath(genpath(pwd));

pasta_ckpt = fullfile(pwd, 'checkpoints');
if ~exist(pasta_ckpt, 'dir')
    mkdir(pasta_ckpt);
end

%% 1. SIMULATION PARAMETERS
Nframes = 2;   
Nseeds  = 2tu;    

cenarios   = {'Pedestre', 'Veicular'};
algoritmos = {'Convencional', 'Richardson', 'Proposto'};

% Clean legend labels matching the manuscript style
alg_labels_latex = { ...
    'Conventional', ...
    'Richardson--Urbanke', ...
    'Proposal' ...
};

num_algs = numel(algoritmos);
num_ch   = numel(cenarios);

% 4D Timing Tensor (seconds): tempo(a, ch, s, f)
tempo = zeros(num_algs, num_ch, Nseeds, Nframes);

% 4D Cumulative Cache Footprint Tensor (bytes): cache_acum_bytes(a, ch, s, f)
cache_acum_bytes = zeros(num_algs, num_ch, Nseeds, Nframes);

% Cache footprint tracking (bytes)
% cache_entry_bytes_sum(a, ch, s): sum of byte sizes of unique cached entries in that seed
% cache_entry_bytes_cnt(a, ch, s): number of unique cached entries (misses) in that seed
% cache_entry_bytes_max(a, ch, s): largest single cached entry (bytes) in that seed
cache_entry_bytes_sum = zeros(num_algs, num_ch, Nseeds);
cache_entry_bytes_cnt = zeros(num_algs, num_ch, Nseeds);
cache_entry_bytes_max = zeros(num_algs, num_ch, Nseeds);

% Auxiliary statistics for the paper summary table
stats_misses = zeros(num_algs, num_ch, Nseeds);
stats_hits   = zeros(num_algs, num_ch, Nseeds);
stats_CBs    = zeros(num_ch, Nseeds);
stats_MCS_sw = zeros(num_ch, Nseeds);
stats_BG_sw  = zeros(num_ch, Nseeds);
stats_Zc_sw  = zeros(num_ch, Nseeds);

% Store Seed 1 trace for panels (a) and (b)
traco_plot = cell(1, num_ch);

%% 2. MONTE CARLO BENCHMARK EXECUTION (WITH PER-SEED CHECKPOINTS)
fprintf('=== Starting Monte Carlo Benchmark (Nframes=%d, Nseeds=%d) ===\n', Nframes, Nseeds);

for s = 1:Nseeds
    arq_ckpt = fullfile(pasta_ckpt, sprintf('ckpt_s%03d.mat', s));
    arq_tmp  = fullfile(pasta_ckpt, sprintf('ckpt_s%03d.tmp.mat', s));
    
    if exist(arq_ckpt, 'file')
        fprintf('\n--- Seed s = %d/%d already completed. Loading checkpoint... ---\n', s, Nseeds);
        dados_s = load(arq_ckpt);
        
        tempo(:, :, s, :)                 = dados_s.tempo_s;
        stats_misses(:, :, s)              = dados_s.stats_misses_s;
        stats_hits(:, :, s)                = dados_s.stats_hits_s;
        stats_CBs(:, s)                    = dados_s.stats_CBs_s;
        stats_MCS_sw(:, s)                 = dados_s.stats_MCS_sw_s;
        stats_BG_sw(:, s)                  = dados_s.stats_BG_sw_s;
        stats_Zc_sw(:, s)                  = dados_s.stats_Zc_sw_s;
        cache_entry_bytes_sum(:, :, s)     = dados_s.cache_entry_bytes_sum_s;
        cache_entry_bytes_cnt(:, :, s)     = dados_s.cache_entry_bytes_cnt_s;
        cache_entry_bytes_max(:, :, s)     = dados_s.cache_entry_bytes_max_s;
        
        if isfield(dados_s, 'cache_acum_bytes_s')
            cache_acum_bytes(:, :, s, :) = dados_s.cache_acum_bytes_s;
        else
            cache_acum_bytes(:, :, s, :) = repmat(dados_s.cache_entry_bytes_sum_s, [1, 1, 1, Nframes]);
        end
        
        if s == 1 && isfield(dados_s, 'traco_plot_s1')
            traco_plot = dados_s.traco_plot_s1;
        end
        continue;
    end
    
    fprintf('\n--- Seed s = %d/%d ---\n', s, Nseeds);
    
    tempo_s                 = zeros(num_algs, num_ch, 1, Nframes);
    cache_acum_bytes_s      = zeros(num_algs, num_ch, 1, Nframes);
    stats_misses_s          = zeros(num_algs, num_ch);
    stats_hits_s            = zeros(num_algs, num_ch);
    stats_CBs_s             = zeros(num_ch, 1);
    stats_MCS_sw_s          = zeros(num_ch, 1);
    stats_BG_sw_s           = zeros(num_ch, 1);
    stats_Zc_sw_s           = zeros(num_ch, 1);
    cache_entry_bytes_sum_s = zeros(num_algs, num_ch);
    cache_entry_bytes_cnt_s = zeros(num_algs, num_ch);
    cache_entry_bytes_max_s = zeros(num_algs, num_ch);
    traco_plot_s1           = cell(1, num_ch);
    
    for ch = 1:num_ch
        % Generate trace once per seed/scenario; reuse across all algorithms
        traco = gerar_traco_5gnr(cenarios{ch}, Nframes, s);
        
        if s == 1
            traco_plot_s1{ch} = traco;
            traco_plot{ch}    = traco;
        end
        
        % Channel transition statistics for current seed
        mcs_vec = arrayfun(@(x) x.TBs(1).MCS, traco);
        bg_vec  = arrayfun(@(x) x.TBs(1).BGn, traco);
        zc_vec  = arrayfun(@(x) x.TBs(1).Zc,  traco);
        cb_vec  = arrayfun(@(x) sum([x.TBs.C]), traco);
        
        stats_MCS_sw_s(ch) = sum(diff(mcs_vec) ~= 0);
        stats_BG_sw_s(ch)  = sum(diff(bg_vec)  ~= 0);
        stats_Zc_sw_s(ch)  = sum(diff(zc_vec)  ~= 0);
        stats_CBs_s(ch)    = sum(cb_vec);
        
        for a = 1:num_algs
            fprintf('  [%s | %s] Processing %d frames...\n', cenarios{ch}, algoritmos{a}, Nframes);
            cache = criar_cache_vazio();
            
            for f = 1:Nframes
                tQuadro = 0;
                
                for j = 1:numel(traco(f).TBs)
                    tb    = traco(f).TBs(j);
                    chave = criar_chave_estrutura(tb);
                    
                    if ~cache_contem(cache, chave)
                        stats_misses_s(a, ch) = stats_misses_s(a, ch) + 1;
                        stats_hits_s(a, ch)   = stats_hits_s(a, ch) + (tb.C - 1);
                        
                        t0    = tic;
                        dados = preparar_estrutura(algoritmos{a}, tb);
                        tPrep = toc(t0);
                        
                        entry_bytes = medir_tamanho_bytes(dados);
                        cache_entry_bytes_sum_s(a, ch) = cache_entry_bytes_sum_s(a, ch) + entry_bytes;
                        cache_entry_bytes_cnt_s(a, ch) = cache_entry_bytes_cnt_s(a, ch) + 1;
                        cache_entry_bytes_max_s(a, ch) = max(cache_entry_bytes_max_s(a, ch), entry_bytes);
                        
                        cache = guardar(cache, chave, dados);
                    else
                        stats_hits_s(a, ch) = stats_hits_s(a, ch) + tb.C;
                        
                        tPrep = 0;
                        dados = consultar(cache, chave);
                    end
                    
                    t0 = tic;
                    cw = codificar_blocos_do_TB(algoritmos{a}, tb, dados);
                    tEnc = toc(t0);
                    
                    % Out-of-benchmark syndrome validation (Seed 1, first 5 frames)
                    if s == 1 && f <= 5
                        validar_fora_do_benchmark(cw, tb, algoritmos{a});
                    end
                    
                    tQuadro = tQuadro + tPrep + tEnc;
                end
                
                tempo_s(a, ch, 1, f)            = tQuadro;
                cache_acum_bytes_s(a, ch, 1, f) = cache_entry_bytes_sum_s(a, ch);
            end
        end
    end
    
    % Copy seed results into global tensors
    tempo(:, :, s, :)                 = tempo_s;
    cache_acum_bytes(:, :, s, :)      = cache_acum_bytes_s;
    stats_misses(:, :, s)              = stats_misses_s;
    stats_hits(:, :, s)                = stats_hits_s;
    stats_CBs(:, s)                    = stats_CBs_s;
    stats_MCS_sw(:, s)                 = stats_MCS_sw_s;
    stats_BG_sw(:, s)                  = stats_BG_sw_s;
    stats_Zc_sw(:, s)                  = stats_Zc_sw_s;
    cache_entry_bytes_sum(:, :, s)     = cache_entry_bytes_sum_s;
    cache_entry_bytes_cnt(:, :, s)     = cache_entry_bytes_cnt_s;
    cache_entry_bytes_max(:, :, s)     = cache_entry_bytes_max_s;
    
    % Atomic checkpoint save
    if s == 1
        save(arq_tmp, 'tempo_s', 'cache_acum_bytes_s', 'stats_misses_s', 'stats_hits_s', ...
             'stats_CBs_s', 'stats_MCS_sw_s', 'stats_BG_sw_s', 'stats_Zc_sw_s', ...
             'cache_entry_bytes_sum_s', 'cache_entry_bytes_cnt_s', 'cache_entry_bytes_max_s', ...
             'traco_plot_s1', '-v7.3');
    else
        save(arq_tmp, 'tempo_s', 'cache_acum_bytes_s', 'stats_misses_s', 'stats_hits_s', ...
             'stats_CBs_s', 'stats_MCS_sw_s', 'stats_BG_sw_s', 'stats_Zc_sw_s', ...
             'cache_entry_bytes_sum_s', 'cache_entry_bytes_cnt_s', 'cache_entry_bytes_max_s', ...
             '-v7.3');
    end
    movefile(arq_tmp, arq_ckpt, 'f');
    fprintf('  [Checkpoint saved] %s\n', arq_ckpt);
end

%% 3. POST-PROCESSING: CUMULATIVE MEAN, CUMULATIVE TIME & 95% CONFIDENCE INTERVALS
% Convert seconds to milliseconds (ms) for Figure 6
tempo_ms = 1000 * tempo;

% Cumulative average per realization along dimension 4: cumsum(..., 4) ./ (1:Nframes)
divisor_N    = reshape(1:Nframes, 1, 1, 1, Nframes);
media_acum_s = cumsum(tempo_ms, 4) ./ divisor_N; % Dimensions: (a, ch, s, f)

% Aggregate across seeds (dimension 3) and compute 95% Student-t CI for each N
media_agregada = reshape(mean(media_acum_s, 3), [num_algs, num_ch, Nframes]);
if Nseeds > 1
    std_agregado = reshape(std(media_acum_s, 0, 3), [num_algs, num_ch, Nframes]);
    gl           = Nseeds - 1; % Degrees of freedom (base MATLAB via betaincinv)
    t_critico    = sqrt(gl * (1 / betaincinv(0.05, gl / 2, 0.5) - 1));
    ic_95        = t_critico * (std_agregado / sqrt(Nseeds));
else
    ic_95 = zeros(num_algs, num_ch, Nframes);
end

% Cumulative elapsed execution time (in seconds) across frames per algorithm
tempo_acum_s_seeds = cumsum(tempo, 4); % Dimensions: (a, ch, s, f) in seconds
tempo_acum_s_med   = reshape(mean(tempo_acum_s_seeds, 3), [num_algs, num_ch, Nframes]);

% Cache footprint aggregation across seeds (in MB = 1024^2 bytes)
BYTES_PER_MB = 1024^2;

cache_acum_mb_quadros = cache_acum_bytes / BYTES_PER_MB; % (a, ch, s, f)
cache_acum_mb_med     = reshape(mean(cache_acum_mb_quadros, 3), [num_algs, num_ch, Nframes]);

cache_total_mb_med = reshape(mean(cache_entry_bytes_sum, 3), [num_algs, num_ch]) / BYTES_PER_MB;
cache_max_mb_med   = reshape(mean(cache_entry_bytes_max, 3), [num_algs, num_ch]) / BYTES_PER_MB;

entry_mean_bytes = cache_entry_bytes_sum ./ max(1, cache_entry_bytes_cnt);
entry_mean_bytes(cache_entry_bytes_cnt == 0) = 0;
cache_entry_mb_med = reshape(mean(entry_mean_bytes, 3), [num_algs, num_ch]) / BYTES_PER_MB;

%% 4. SUMMARY TABLE OUTPUT FOR THE MANUSCRIPT
fprintf('\n=== AGGREGATED SUMMARY FOR PAPER TABLE (%d Seeds x %d Frames) ===\n', Nseeds, Nframes);
for ch = 1:num_ch
    total_cbs_med = mean(stats_CBs(ch, :));
    misses_med    = mean(stats_misses(1, ch, :));
    hits_med      = mean(stats_hits(1, ch, :));
    hit_rate_med  = 100 * hits_med / total_cbs_med;
    
    fprintf('Scenario: %s\n', cenarios{ch});
    fprintf('  - Total Code Blocks/seed: %.1f (Mean: %.2f CB/Frame)\n', ...
        total_cbs_med, total_cbs_med / Nframes);
    fprintf('  - Mean Transitions: I_MCS = %.1f | BG = %.1f | Z_c = %.1f\n', ...
        mean(stats_MCS_sw(ch, :)), mean(stats_BG_sw(ch, :)), mean(stats_Zc_sw(ch, :)));
    fprintf('  - Mean Cache Misses (BG, Z_c): %.1f | Cache Hit Rate (per CB): %.1f%%\n', ...
        misses_med, hit_rate_med);
    
    for a = 1:num_algs
        m_final  = media_agregada(a, ch, end);
        ic_final = ic_95(a, ch, end);
        fprintf('  - %-12s -> Latency: %8.3f +- %6.3f ms/frame | Total Time: %7.3f s | Cache Total: %7.3f MB (Avg/entry: %7.3f MB, Max: %7.3f MB)\n', ...
            alg_labels_latex{a}, m_final, ic_final, tempo_acum_s_med(a, ch, end), ...
            cache_total_mb_med(a, ch), cache_entry_mb_med(a, ch), cache_max_mb_med(a, ch));
    end
    fprintf('\n');
end

%% 5. IEEE PUBLICATION-GRADE FIGURE GENERATION (MATCHING MANUSCRIPT STYLE)
fig6 = figure('Name', 'Figure 6 - Dynamic MCS Adaptation Benchmark', ...
              'Units', 'pixels', 'Position', [100, 80, 960, 640], ...
              'Color', 'w', 'InvertHardcopy', 'off');

tlo = tiledlayout(2, 2, 'TileSpacing', 'compact', 'Padding', 'compact');

quadros_zoom = 1:min(100, Nframes);
eixo_q       = 1:Nframes;
xmax_zoom    = max(2, max(quadros_zoom));
xmax_full    = max(2, Nframes);

% Exact colors and markers matching the existing manuscript figure:
%   1. Blue with circles ('o')          - Conventional
%   2. Orange with squares ('s')        - Richardson-Urbanke
%   3. Olive Green with triangles ('^') - Proposal
cores = [0.0000, 0.4470, 0.7410;   % MATLAB/IEEE Blue
         0.8500, 0.3250, 0.0980;   % MATLAB/IEEE Orange
         0.4660, 0.6740, 0.1880];  % MATLAB/IEEE Green (matches paper)
marcadores = {'o', 's', '^'};

% Automatically space markers so the curve looks clean for any Nframes
passo_marcador = max(1, round(Nframes / 20));
idx_marcadores = unique([1 : passo_marcador : Nframes, Nframes]);

% --- Panel (a): Pedestrian MCS Sequence ---
ax1 = nexttile(tlo, 1);
mcs_ped = arrayfun(@(x) x.TBs(1).MCS, traco_plot{1}(quadros_zoom));
stairs(ax1, quadros_zoom, mcs_ped, 'LineWidth', 1.6, 'Color', cores(1, :));
formatar_eixo_academico(ax1);
ylim(ax1, [0 28]); xlim(ax1, [1 xmax_zoom]);
title(ax1, '\textbf{(a) Pedestrian Scenario: $I_{\mathrm{MCS}}$ Trajectory}', ...
      'Interpreter', 'latex', 'FontSize', 11.5, 'Color', 'k');
xlabel(ax1, 'NR Frame Index ($n$)', 'Interpreter', 'latex', 'FontSize', 11, 'Color', 'k');
ylabel(ax1, 'MCS Index ($I_{\mathrm{MCS}}$)', 'Interpreter', 'latex', 'FontSize', 11, 'Color', 'k');

% --- Panel (b): Vehicular MCS Sequence ---
ax2 = nexttile(tlo, 2);
mcs_vei = arrayfun(@(x) x.TBs(1).MCS, traco_plot{2}(quadros_zoom));
stairs(ax2, quadros_zoom, mcs_vei, 'LineWidth', 1.6, 'Color', cores(1, :));
formatar_eixo_academico(ax2);
ylim(ax2, [0 28]); xlim(ax2, [1 xmax_zoom]);
title(ax2, '\textbf{(b) Vehicular Scenario: $I_{\mathrm{MCS}}$ Trajectory}', ...
      'Interpreter', 'latex', 'FontSize', 11.5, 'Color', 'k');
xlabel(ax2, 'NR Frame Index ($n$)', 'Interpreter', 'latex', 'FontSize', 11, 'Color', 'k');
ylabel(ax2, 'MCS Index ($I_{\mathrm{MCS}}$)', 'Interpreter', 'latex', 'FontSize', 11, 'Color', 'k');

% Y-axis limits for cumulative latency panels
ymin_val = 10^floor(log10(max(1e-3, min(media_agregada(:)) * 0.7)));
ymax_val = 10^ceil(log10(max(media_agregada(:)) * 1.4));

titulos_cd = { ...
    '\textbf{(c) Pedestrian: Cumulative Mean Encoding Latency}', ...
    '\textbf{(d) Vehicular: Cumulative Mean Encoding Latency}' ...
};

% --- Panels (c) and (d): Clean Cumulative Mean Latency Curves ---
for ch = 1:2
    ax = nexttile(tlo, 2 + ch);
    hold(ax, 'on');
    h_lines = zeros(1, num_algs);
    
    for a = 1:num_algs
        curva_m = reshape(media_agregada(a, ch, :), 1, Nframes);
        
        h_lines(a) = plot(ax, eixo_q, curva_m, ...
                          'LineStyle', '-', ...
                          'LineWidth', 1.6, ...
                          'Color', cores(a, :), ...
                          'Marker', marcadores{a}, ...
                          'MarkerSize', 5.5, ...
                          'MarkerIndices', idx_marcadores);
    end
    
    set(ax, 'YScale', 'log');
    formatar_eixo_academico(ax);
    ylim(ax, [ymin_val ymax_val]);
    xlim(ax, [1 xmax_full]);
    
    title(ax, titulos_cd{ch}, 'Interpreter', 'latex', 'FontSize', 11.5, 'Color', 'k');
    xlabel(ax, 'Number of Processed Frames ($n$)', 'Interpreter', 'latex', 'FontSize', 11, 'Color', 'k');
    ylabel(ax, 'Cumulative Mean Latency, $\bar{T}(n)$ (ms)', 'Interpreter', 'latex', 'FontSize', 11, 'Color', 'k');
    
    leg = legend(ax, h_lines, alg_labels_latex, 'Location', 'northeast', ...
                 'Interpreter', 'latex', 'FontSize', 9.5);
    set(leg, 'Color', 'w', 'EdgeColor', 'k', 'TextColor', 'k', 'Box', 'on', 'LineWidth', 0.8);
end

% Save raw benchmark data + cache stats + editable MATLAB figure, Vector PDF, and 600 DPI PNG
save('Resultados_Benchmark_LDPC.mat', 'tempo', 'tempo_acum_s_med', 'media_agregada', 'ic_95', 'traco_plot', ...
     'stats_misses', 'stats_hits', 'stats_CBs', 'stats_MCS_sw', 'stats_BG_sw', 'stats_Zc_sw', ...
     'cache_entry_bytes_sum', 'cache_entry_bytes_cnt', 'cache_entry_bytes_max', ...
     'cache_acum_bytes', 'cache_acum_mb_med', ...
     'cache_total_mb_med', 'cache_entry_mb_med', 'cache_max_mb_med', ...
     'Nframes', 'Nseeds');
savefig(fig6, 'Figure6_LDPC_Dynamic_MCS.fig');
set(fig6, 'ToolBar', 'none');
exportgraphics(fig6, 'Figure6_LDPC_Dynamic_MCS.pdf', 'ContentType', 'vector', 'BackgroundColor', 'white');
exportgraphics(fig6, 'Figure6_LDPC_Dynamic_MCS.png', 'Resolution', 600, 'BackgroundColor', 'white');
fprintf('Data saved to "Resultados_Benchmark_LDPC.mat" and Figure 6 exported (.pdf and .png).\n');

%% 5B. IEEE PUBLICATION-GRADE CUMULATIVE CACHE OVER TIME IN SECONDS (IN MB)
fig7 = figure('Name', 'Figure 7 - Cumulative Cache Footprint over Time', ...
              'Units', 'pixels', 'Position', [140, 100, 960, 420], ...
              'Color', 'w', 'InvertHardcopy', 'off');

tlo_c = tiledlayout(1, 2, 'TileSpacing', 'compact', 'Padding', 'compact');

titulos_cache = { ...
    '\textbf{(a) Pedestrian: Cumulative Cache Footprint}', ...
    '\textbf{(b) Vehicular: Cumulative Cache Footprint}' ...
};

vals_pos_c = cache_acum_mb_med(cache_acum_mb_med > 0);
if isempty(vals_pos_c)
    ymin_c = 1e-2;
    ymax_c = 10;
else
    ymin_c = 10^floor(log10(min(vals_pos_c) * 0.7));
    ymax_c = 10^ceil(log10(max(vals_pos_c) * 1.4));
end

vals_pos_t = tempo_acum_s_med(tempo_acum_s_med > 0);
if isempty(vals_pos_t)
    xmin_t = 1e-3;
    xmax_t = 10;
else
    xmin_t = 10^floor(log10(min(vals_pos_t) * 0.8));
    xmax_t = 10^ceil(log10(max(vals_pos_t) * 1.2));
end

for ch = 1:num_ch
    ax_c = nexttile(tlo_c, ch);
    hold(ax_c, 'on');
    h_c = zeros(1, num_algs);
    
    for a = 1:num_algs
        eixo_t       = reshape(tempo_acum_s_med(a, ch, :), 1, Nframes);
        curva_c      = reshape(cache_acum_mb_med(a, ch, :), 1, Nframes);
        curva_c_plot = max(curva_c, ymin_c * 0.8);
        
        h_c(a) = plot(ax_c, eixo_t, curva_c_plot, ...
                      'LineStyle', '-', ...
                      'LineWidth', 1.6, ...
                      'Color', cores(a, :), ...
                      'Marker', marcadores{a}, ...
                      'MarkerSize', 5.5, ...
                      'MarkerIndices', idx_marcadores);
    end
    
    set(ax_c, 'XScale', 'log', 'YScale', 'log');
    formatar_eixo_academico(ax_c);
    xlim(ax_c, [xmin_t, xmax_t]);
    ylim(ax_c, [ymin_c, ymax_c]);
    
    title(ax_c, titulos_cache{ch}, 'Interpreter', 'latex', 'FontSize', 11.5, 'Color', 'k');
    xlabel(ax_c, 'Cumulative Execution Time (s)', 'Interpreter', 'latex', 'FontSize', 11, 'Color', 'k');
    ylabel(ax_c, 'Cumulative Cache Size (MB)', 'Interpreter', 'latex', 'FontSize', 11, 'Color', 'k');
    
    leg_c = legend(ax_c, h_c, alg_labels_latex, 'Location', 'southeast', ...
                   'Interpreter', 'latex', 'FontSize', 9.5);
    set(leg_c, 'Color', 'w', 'EdgeColor', 'k', 'TextColor', 'k', 'Box', 'on', 'LineWidth', 0.8);
end

savefig(fig7, 'Figure7_LDPC_Cache_Footprint.fig');
set(fig7, 'ToolBar', 'none');
exportgraphics(fig7, 'Figure7_LDPC_Cache_Footprint.pdf', 'ContentType', 'vector', 'BackgroundColor', 'white');
exportgraphics(fig7, 'Figure7_LDPC_Cache_Footprint.png', 'Resolution', 600, 'BackgroundColor', 'white');
fprintf('Cache over time figure exported to "Figure7_LDPC_Cache_Footprint.pdf" and ".png".\n');

%% ========================================================================
%  MODULAR HELPER FUNCTIONS
%  ========================================================================

function nbytes = medir_tamanho_bytes(val)
    % Recursively sums byte footprint of structs, cells, and numeric/logical arrays
    if isstruct(val)
        nbytes = 0;
        campos = fieldnames(val);
        for k = 1:numel(val)
            for i = 1:numel(campos)
                nbytes = nbytes + medir_tamanho_bytes(val(k).(campos{i}));
            end
        end
    elseif iscell(val)
        nbytes = 0;
        for i = 1:numel(val)
            nbytes = nbytes + medir_tamanho_bytes(val{i});
        end
    else
        info = whos('val');
        nbytes = info.bytes;
    end
end

function formatar_eixo_academico(ax)
    % Matches exact IEEE / manuscript style with crisp black borders and ticks
    grid(ax, 'on');
    box(ax, 'on');
    set(ax, 'Color', 'w', ...
            'XColor', 'k', 'YColor', 'k', ...
            'TickLabelInterpreter', 'latex', ...
            'FontSize', 10.5, ...
            'LineWidth', 1.0, ...
            'TickDir', 'in', ...
            'TickLength', [0.015 0.015], ...
            'GridAlpha', 0.22, ...
            'MinorGridAlpha', 0.12, ...
            'GridColor', [0.15 0.15 0.15], ...
            'MinorGridColor', [0.25 0.25 0.25]);
end

function traco = gerar_traco_5gnr(cenario, Nframes, semente)
    if strcmpi(cenario, 'Pedestre')
        rng(1000 + semente);
    else
        rng(5000 + semente);
    end
    
    % 3GPP TS 38.214 - Table 5.1.3.1-1: [MCS, Qm, R_x1024]
    tabela_MCS = [
         0, 2, 120;   1, 2, 157;   2, 2, 193;   3, 2, 251;   4, 2, 308;
         5, 2, 379;   6, 2, 449;   7, 2, 526;   8, 2, 602;   9, 2, 679;
        10, 4, 340;  11, 4, 378;  12, 4, 434;  13, 4, 490;  14, 4, 553;
        15, 4, 616;  16, 4, 658;  17, 6, 438;  18, 6, 466;  19, 6, 517;
        20, 6, 567;  21, 6, 616;  22, 6, 666;  23, 6, 719;  24, 6, 772;
        25, 6, 822;  26, 6, 873;  27, 6, 910;  28, 6, 948
    ];
    
    N_RE_slot = 51 * 12 * 12;
    mcs_atual = 14;
    
    traco = repmat(struct('TBs', []), 1, Nframes);
    
    for f = 1:Nframes
        if strcmpi(cenario, 'Pedestre')
            if mod(f, 25) == 1
                passo = randi([-1, 1]);
                mcs_atual = min(max(mcs_atual + passo, 12), 16);
            end
        else
            mcs_atual = randi([1, 27]);
        end
        
        Qm = tabela_MCS(mcs_atual + 1, 2);
        R  = tabela_MCS(mcs_atual + 1, 3) / 1024;
        
        fator_carga = 0.25 + 0.05 * mod(mcs_atual, 5);
        A = max(120, 8 * round((N_RE_slot * Qm * R * fator_carga) / 8));
        
        % 3GPP TS 38.212 pre-encoding chain
        BGn         = Base_Graph_selector(A, R);
        tb_bits     = randi([0 1], 1, A);
        tb_crc      = crc_generator(tb_bits);
        TB_with_CRC = [tb_bits, tb_crc];
        
        [cbs_raw, C, K_prime, ~] = codeBlockSegmentation(TB_with_CRC, BGn);
        cbs_crc                  = codeblockcrcimplementation(cbs_raw, C);
        [Zc, Kb]                 = Zc_selector(K_prime, BGn);
        
        Kb_max  = 22; if BGn == 2; Kb_max = 10; end
        K_total = Kb_max * Zc;
        cbs_f   = codeBlockFiller(cbs_crc, C, K_total);
        
        tb_struct = struct( ...
            'MCS', mcs_atual, ...
            'Qm',  Qm, ...
            'R',   R, ...
            'A',   A, ...
            'BGn', BGn, ...
            'C',   C, ...
            'Zc',  Zc, ...
            'Kb',  Kb, ...
            'cbs', {cbs_f} ...
        );
        
        traco(f).TBs = tb_struct;
    end
end

function cache = criar_cache_vazio()
    cache = containers.Map('KeyType', 'char', 'ValueType', 'any');
end

function chave = criar_chave_estrutura(tb)
    chave = sprintf('BG%d_Zc%d', tb.BGn, tb.Zc);
end

function flag = cache_contem(cache, chave)
    flag = isKey(cache, chave);
end

function cache = guardar(cache, chave, dados)
    cache(chave) = dados;
end

function dados = consultar(cache, chave)
    dados = cache(chave);
end

function dados = preparar_estrutura(algoritmo, tb)
    [BG_mat, i_ls] = baseGraph_generator(tb.BGn, tb.Zc);
    H_mat          = H_matrix_generator(BG_mat, tb.Zc);
    
    switch algoritmo
        case 'Convencional'
            dados = G_matrix_generator_2(H_mat, tb.Zc);
            
        case 'Richardson'
            dados = ldpc_encode_nr_preprocess(H_mat, tb.Zc);
            
        case 'Proposto'
            dados = H_matrix_codeword_preprocess(H_mat, tb.Zc, tb.BGn, i_ls);
            
        otherwise
            error('Unknown algorithm: %s', algoritmo);
    end
end

function cw = codificar_blocos_do_TB(algoritmo, tb, dados)
    C     = tb.C;
    cbs_f = tb.cbs;
    
    switch algoritmo
        case 'Convencional'
            cw = codeBlockEncoding(cbs_f, C, dados);
            
        case 'Richardson'
            cw = cell(1, C);
            for i = 1:C
                code_block_GF2 = cbs_f{i};
                code_block_GF2(code_block_GF2 == -1) = 0;
                cw{i} = ldpc_encode_nr_process(code_block_GF2, dados);
            end
            
        case 'Proposto'
            cw = cell(1, C);
            for i = 1:C
                code_block_GF2 = cbs_f{i};
                code_block_GF2(code_block_GF2 == -1) = 0;
                cw{i} = H_matrix_codeword_generator_process(code_block_GF2, dados);
            end
    end
end

function validar_fora_do_benchmark(cw, tb, algoritmo)
    if strcmp(algoritmo, 'Richardson')
        return;
    end
    [BG_mat, ~] = baseGraph_generator(tb.BGn, tb.Zc);
    H_mat       = H_matrix_generator(BG_mat, tb.Zc);
    for i = 1:tb.C
        c_vec = double(cw{i}(:));
        if any(mod(H_mat * c_vec, 2) ~= 0)
            error('Syndrome check failed in %s (BG%d, Zc=%d)!', ...
                algoritmo, tb.BGn, tb.Zc);
        end
    end
end