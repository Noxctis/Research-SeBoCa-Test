function mixr1_setup(benchFile)
% mixr1_setup            run once per MATLAB session, or from the model's PreLoadFcn callback
% mixr1_setup(file)      use a different bench file
% Loads the bench calibration and limits, and creates the four student values as tunable
% parameters so Dashboard blocks can change them while the model runs on the Pi.
% The mode always starts at 0 (everything off).
here = fileparts(mfilename('fullpath'));
addpath(here);
if nargin < 1
    benchFile = fullfile(here, 'bench_mixr1.json');
end
b = load_bench(benchFile);

mk('student_mode', 0);      % 0 off, 1 or 2 = student modes (3 = instructor drain, set from MATLAB only)
mk('student_sp',   100);    % setpoint in mm (students use 50 to 250)
mk('student_band', 5);      % band in percent of the setpoint (students use 5 to 10)
mk('student_pumpV', 9);     % OLD pump knob in volts. Unused once the pump is rewired to student_pumpFlow.
mk('student_pumpFlow', 500);% pump flow in L/h (valid range: the flow at 6 V up to pump_flow_max_Lph, about 330 to 660)
% Flow to volts: the pump flow is taken as proportional to the volts, anchored at the measured free flow at
% pump_flow_ref_V (12 V). Used by a Gain block between student_pumpFlow and the Controller's pumpV input.
assignin('base', 'mixr1_V_per_Lph', b.pump_flow_ref_V / b.pump_flow_max_Lph);
assignin('base', 'mixr1_Lph_per_V', b.pump_flow_max_Lph / b.pump_flow_ref_V);
fprintf('Student values ready: mode 0, setpoint 100 mm, band 5 %%, pump 500 L/h.\n');
end

function mk(name, value)
p = Simulink.Parameter(value);
p.CoderInfo.StorageClass = 'ExportedGlobal';
assignin('base', name, p);
end