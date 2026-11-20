# Original development configuration uses a 50 MHz oscillator.
create_clock -name sys_clk -period 20.000 [get_ports {sys_clk}]
derive_clock_uncertainty

# Interface input/output delays depend on the verified board and peripheral
# connections. Keep the main clock constrained and report unconstrained I/O
# during bench commissioning. The sensor and switch inputs are synchronized
# or sampled explicitly in the drivers.
