function [x, LB, y] = MP2()
%% =================  参数设置（可根据论文后面数值算例填）  =================
T = 24;             % 时段数，按小时
dt = 1;             % 调度步长

% 负荷、风、光预测（这里先用你已有的曲线或随便给一组测试数据）
P_L_hat   = 30000 * [0.4658 0.4601 0.5574 0.5325 0.5744 0.6061 0.6106 0.6636 ...
                    0.7410 0.7080 0.7598 0.8766 0.7646 0.7511 0.6721 0.5869 ...
                    0.6159 0.6378 0.6142 0.6752 0.6397 0.5974 0.5432 0.4803];  % kW

alpha_w   = [0.6 0.58 0.55 0.5 0.52 0.55 0.6 0.65 0.7 0.72 0.75 0.78 ...
             0.8 0.78 0.75 0.7 0.65 0.6 0.6 0.62 0.65 0.68 0.66 0.64];         % 风功率系数（0-1）

alpha_pv  = [0 0 0 0 0 0.0465 0.1466 0.3135 0.4756 0.5213 0.6563 1.0 ...
             0.7422 0.6817 0.4972 0.4629 0.2808 0.0948 0.0109 0 0 0 0 0];      % 光伏系数（0-1）

price_buy  = [0.48 0.48 0.48 0.48 0.48 0.48 0.48 0.9 1.35 1.35 1.35 0.9 ...
              0.9 0.9 0.9 0.9 0.9 0.9 1.35 1.35 1.35 1.35 1.35 0.48];          % 购电电价
price_sell = price_buy * 0;  % 余电上网电价，可根据论文设定

% -------- 投资成本（单位成本） --------
c_w_cap   = 4200;     % 元/kW 风电容量投资（示意）
c_pv_cap  = 2000;     % 元/kW 光伏容量投资
c_e_cap   = 1500;     % 元/kWh 储能能量容量成本
c_p_cap   = 800;      % 元/kW  储能功率容量成本
c_ccs_cap = 4000;      % CCS额定功率投资成本[元/kW]，可设4000–8000
c_sink_cap= 30;      % 元/(tCO2/年) 碳汇固碳能力投资

% 运行成本（单位功率）
c_w_run   = 0.02;     % 元/(kWh) 风电运行成本
c_pv_run  = 0.015;    % 元/(kWh) 光伏运行成本
c_ess_run = 0.01;     % 元/(kWh) 储能运行成本（充放电损耗）
c_ccs_run = 0.05;     % 元/(kWh) CCS 用电运行成本

% 储能参数（与原文类似）:contentReference[oaicite:13]{index=13}
eta_ch  = 0.95;
eta_dis = 0.95;
E_ess_min0 = 500;      % kWh
E_ess_max0 = 2000;     % kWh
E_ess0     = 1000;     % 初始能量


% ---------- 新增：净负荷平滑相关变量 ----------
L_net     = sdpvar(1, T);   % 净负荷 L_net(t)
Lnet_max  = sdpvar(1, 1);   % 净负荷最大值
Lnet_min  = sdpvar(1, 1);   % 净负荷最小值

% 碳排放参数（LCA + 电网 + 非电）—— 这里用占位形式，数值你可以从后面算例填 :contentReference[oaicite:14]{index=14}
mu        = 100;       % 碳偏好系数 μ（权重）
EF_pv_build  = 1770;      % tCO2 / MW 光伏全生命周期排放系数
EF_w_build   = 1000;      % tCO2 / MW 风电全生命周期排放系数
gamma_grid= 0.8;       % tCO2 / MWh 购电排放系数
E_non_elec= 100;        % tCO2 非电能源排放（示意）
gamma_sink= 1.0;       % tCO2 / (tCO2/年) 碳汇削减系数（这里相当于 1:1）

L_w_year = 20;
L_pv_year = 25;

% CCS 减碳效率 :contentReference[oaicite:15]{index=15}
eta_CCS   = 0.9;       % 碳捕获效率
k_CCS     = 1/350;       % tCO2 / (kWh) 单位捕获能耗对应捕获量（占位）

% 绿电比例约束参数（24-26）:contentReference[oaicite:16]{index=16}
alpha_green = 0.4;     % 至少 40% 用电由绿电满足

% 配网交互功率上限
P_grid_max = 1500;     % kW

%% =================  决策变量  =================
% ---------- 第一阶段：容量变量 ----------
P_w_cap   = sdpvar(1, 1);    % 风电容量 kW
P_pv_cap  = sdpvar(1, 1);    % 光伏容量 kW
E_ess_cap = sdpvar(1, 1);    % 储能能量容量 kWh
P_ess_cap = sdpvar(1, 1);    % 储能功率容量 kW
P_CCS_cap = sdpvar(1,1);   % CCS装置额定电功率[kW]
Q_sink_cap= sdpvar(1, 1);    % 碳汇年固碳能力 tCO2/年

% ---------- 第二阶段：日内运行变量 ----------
P_w   = sdpvar(1, T);        % 风电出力 kW
P_pv  = sdpvar(1, T);        % 光伏出力 kW
P_ch  = sdpvar(1, T);        % 储能充电 kW
P_dis = sdpvar(1, T);        % 储能放电 kW
E_ess = sdpvar(1, T);        % 储能能量状态 kWh

P_buy = sdpvar(1, T);        % 购电 kW
P_sell= sdpvar(1, T);        % 售电 kW

P_CCS = sdpvar(1, T);        % CCS 用电功率 kW
Q_CCS = sdpvar(1, T);        % CCS 当期捕获量 tCO2


% 非负约束都在后面统一加

%% =================  约束集合 C =================
C = [];

% ---- 容量变量下界（也可设置上界）----
C = [C, P_w_cap   >= 0];
C = [C, P_pv_cap  >= 0];
C = [C, E_ess_min0 <= E_ess_cap <= E_ess_max0];
C = [C, E_ess_cap >= E_ess0];    % 确保初始SOC不会超出容量
C = [C, P_ess_cap >= 0];
C = [C, 0 <= P_CCS_cap <= 2000];   % 上限可根据园区规模随便给，比如2MW
C = [C, Q_sink_cap>= 0];

% ---- 风光出力约束（21-22，对应“出力不超过容量 × 系数”）:contentReference[oaicite:17]{index=17}
C = [C, 0 <= P_w  <= P_w_cap  * alpha_w];
C = [C, 0 <= P_pv <= P_pv_cap * alpha_pv];

% ---- 储能功率/能量约束（3-7）
C = [C, 0 <= P_ch  <= P_ess_cap];
C = [C, 0 <= P_dis <= P_ess_cap];

tau_min = 3;   % 储能至少是3小时型
tau_max = 6;   % 最大不超过6小时型

C = [C, E_ess_cap >= tau_min * P_ess_cap];
C = [C, E_ess_cap <= tau_max * P_ess_cap];

P_ess_cap >= 0.3 * max(P_L_hat);   % 例如功率至少覆盖负荷峰值的15%

% 碳汇面积约束
Q_sink_cap_max = 500;               % 你先随便设一个，比如 500 tCO2/年，看趋势
C = [C, 0 <= Q_sink_cap <= Q_sink_cap_max];

% 能量平衡 & SoC
for t = 1:T
    if t == 1
        C = [C, E_ess(t) == E_ess0 + (eta_ch*P_ch(t) - P_dis(t)/eta_dis)*dt];
    else
        C = [C, E_ess(t) == E_ess(t-1) + (eta_ch*P_ch(t) - P_dis(t)/eta_dis)*dt];
    end
    C = [C, E_ess_min0 <= E_ess(t) <= E_ess_cap];  % 上下限
end
% 日末 SoC 回到初值（循环调度）
C = [C, E_ess(end) == E_ess0];

% ---- 购售电功率约束 ----
C = [C, 0 <= P_buy <= P_grid_max];
C = [C, 0 <= P_sell<= P_grid_max];

% ---- 功率平衡约束（23）:contentReference[oaicite:20]{index=20}
for t = 1:T
    C = [C, ...
        P_w(t) + P_pv(t) + P_dis(t) + P_buy(t)  ...
        == P_L_hat(t) + P_ch(t) + P_CCS(t)+P_sell];
end

%% ---- 新增：净负荷定义与平滑约束 ----
% 这里定义：L_net(t) = 负荷  + CCS - 风 - 光
for t = 1:T
    C = [C, L_net(t) == P_L_hat(t)+P_CCS- P_w(t)- P_pv(t)];
    
    % 约束 L_net(t) 落在 [Lnet_min, Lnet_max] 区间内
    C = [C, L_net(t) <= Lnet_max];
    C = [C, L_net(t) >= Lnet_min];
end

% 峰谷差
Delta_Lnet = Lnet_max - Lnet_min;
% 允许的最大峰谷差（这里用负荷最大值的 60% 作为示例）
Delta_max = 0.05 * max(P_L_hat);

% 新增可靠性/平滑约束：净负荷峰谷差不超过 Delta_max
C = [C, Delta_Lnet <= Delta_max];

% ---- 绿电约束（自建风光占总用电比例）----
% 园区总用电量：负荷 + DR + CCS（你如果只想看负荷也可以去掉 P_CCS）
E_total = sum(P_L_hat) * dt;    

% 园区内部绿电量：全部来自自建风电 + 光伏
E_green = sum(P_w + P_pv) * dt;

% 绿电比例约束
C = [C, E_green >= alpha_green * E_total];

% ---- CCS 约束（10-13）:contentReference[oaicite:22]{index=22}
Q_CCS(t) == eta_CCS * k_CCS * P_CCS(t) * dt;
for t = 1:T
    C = [C, 0 <= P_CCS(t) <= P_CCS_cap];  % 用上层配置约束
    C = [C, Q_CCS(t) == eta_CCS * k_CCS * P_CCS(t) * dt];
end
E_base_day = sum(P_L_hat)*dt*gamma_grid + E_non_elec;  % 基准排放
C = [C, sum(Q_CCS) <= 0.9 * E_base_day];   % CCS最多捕获90%排放

% ---- 碳汇约束（8-9）—— Q_sink_cap 就是年固碳能力，实际日减排按天折算 
Q_sink_day = Q_sink_cap/365;   % 折算到每天减排量（简单处理）

%% =================  目标函数 =================
% ---- 投资成本 C_inv 对一天的等效折算（简单示例：除以年化天数）:contentReference[oaicite:24]{index=24}
C_inv = ( c_w_cap   * P_w_cap  ...
        + c_pv_cap  * P_pv_cap ...
        + c_e_cap   * E_ess_cap...
        + c_p_cap   * P_ess_cap...
        + c_ccs_cap * P_CCS_cap...
        + c_sink_cap* Q_sink_cap ) / 365;   % 折到“每天”的成本

% ---- 日运行成本 C_run（风光、储能、电网、CCS、需求响应）:contentReference[oaicite:25]{index=25}
C_run = 0;
for t = 1:T
    C_run = C_run ...
        + (c_w_run   * P_w(t) ...
        +   c_pv_run * P_pv(t) ...
        +   c_ess_run*(P_ch(t) + P_dis(t)) ...
        +   c_ccs_run*P_CCS(t) ...
        +   price_buy(t)*P_buy(t) ...
        -   price_sell(t)*P_sell(t) ) * dt;
end

% ---- 碳排放 E_carbon（27-33 的简化版本）:contentReference[oaicite:26]{index=26}
% ====== 建设期碳排放（按容量摊到每天） ======

EF_pv_build_MW  = 1770;      % tCO2 / MW
EF_w_build_MW   = 1000;      % tCO2 / MW
EF_pv_build_kW = EF_pv_build_MW / 1000; % tCO2 / kW
EF_w_build_kW  = EF_w_build_MW  / 1000; % tCO2 / kW

E_build_w_day  = EF_w_build_kW  * P_w_cap  / (L_w_year  * 365);
E_build_pv_day = EF_pv_build_kW * P_pv_cap / (L_pv_year * 365);
E_build_day    = E_build_w_day + E_build_pv_day;


% ====== 运行期碳排放 ======
E_pv_run  = 0;                         % 如果认为运行期风光基本零排放，可设 0
E_w_run   = 0;
E_grid    = sum(P_buy) * dt * gamma_grid;
E_non     = E_non_elec;

% CCS与碳汇减排
E_red_CCS  = sum(Q_CCS);
E_red_sink = Q_sink_day * gamma_sink;

% ====== 总碳排放（建设期 + 运行期 - 减排） ======
E_carbon = (E_build_day + E_pv_run + E_w_run + E_grid + E_non) ...
         - (E_red_CCS + E_red_sink);
% ---- 综合目标函数（1）min (C_inv + C_run + μ * E_carbon)
F_obj = C_inv + C_run + mu * E_carbon;

%% =================  求解  =================
ops = sdpsettings('solver','cplex','verbose',0);
result = optimize(C, F_obj, ops);

if result.problem ~= 0
    warning('MP2 求解不成功，YALMIP 返回代码 = %d', result.problem);
end

% 组装输出：第一阶段 x，第二阶段 y，LB = 目标值
x = [value(P_w_cap); value(P_pv_cap); value(E_ess_cap); ...
     value(P_ess_cap); value(P_CCS_cap); value(Q_sink_cap)];

y = [value(P_w), value(P_pv), value(P_ch), value(P_dis), ...
     value(E_ess), value(P_buy), value(P_sell), ...
     value(P_CCS), value(Q_CCS)];

LB = value(F_obj);
C_inv_val    = value(C_inv);
C_run_val    = value(C_run);
E_carbon_val = value(E_carbon);
F_val        = value(F_obj);

fprintf('C_inv = %.2f, C_run = %.2f, E_carbon = %.2f, F = %.2f\n', ...
    C_inv_val, C_run_val, E_carbon_val, F_val);
fprintf('Q_sink_cap = %.2f\n', value(Q_sink_cap));
fprintf('Q_sink_cap = %.2f\n', value(Q_sink_cap));

L_net_val = value(L_net);
Lnet_max_val = value(Lnet_max);
Lnet_min_val = value(Lnet_min);

fprintf('Delta_Lnet = %.2f kW\n', Lnet_max_val - Lnet_min_val);

L_net_val = value(L_net);
plot(L_net_val); hold on;
plot(P_L_hat); legend('净负荷','原负荷');

end

