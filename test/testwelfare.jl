@testset "Test Welfare Balancing" begin
    @testset "Without Storage" begin
        config_file = joinpath(@__DIR__, "config", "config_3bus.yml")
        config = read_config(config_file, log_model_summary=true)
        delete!(config, :build_gen_file) # to maximize power flow across a line so there is merchandising surplus

        data = read_data(config)
        model = setup_model(config, data)

        optimize!(model)
        # solution_summary(model)

        @test check(config, data, model)

        parse_results!(config, data, model)
        process_results!(config, data)

        @test sum(abs, get_raw_result(data, :pflow_dc)) > 0.1

        # Test that revenue of electricity for generators equals the cost for users
        line_loss_rate = config[:line_loss_rate]
        @test compute_result(data, :bus, :elcurt_total) < 1e-6
        @test compute_result(data, :bus, :elserv_total) ≈ (compute_result(data, :gen, :egen_total)) * (1 - line_loss_rate)

        @test compute_result(data, :bus, :distribution_cost_total) ≈ 60 * compute_result(data, :bus, :elserv_total)
        @test compute_result(data, :bus, :merchandising_surplus_total) > 10 # Not truly a requirement, except that we want to design our test case so that this is true.

        @test compute_result(data, :bus, :electricity_cost) - compute_result(data, :bus, :merchandising_surplus_total) ≈ compute_result(data, :gen, :electricity_revenue)
        @test abs(compute_welfare(data, :electricity_payments)) < 1e-6

        # The retail price returns all of the merchandising surplus to users, as welfare does: the competitive and
        # regulated (cost-of-service) shares add up to the total
        ms_comp = compute_result(data, :bus, :merchandising_surplus_comp_total)
        ms_reg = compute_result(data, :bus, :merchandising_surplus_reg_total)
        @test abs(ms_reg) > 1 # the test buses mix competitive and regulated regions
        @test ms_comp + ms_reg ≈ compute_result(data, :bus, :merchandising_surplus_total)
        @test compute_result(data, :bus, :merchandising_surplus_reg_total, :reg_factor=>0) ≈ 0 atol=1e-6
    end

    @testset "Line loss type pflow" begin
        config_file = joinpath(@__DIR__, "config", "config_3bus.yml")
        config = read_config(config_file, log_model_summary=true, line_loss_type="pflow")
        delete!(config, :build_gen_file) # to maximize power flow across a line so there is merchandising surplus

        data = read_data(config)
        model = setup_model(config, data)

        optimize!(model)

        @test check(config, data, model)

        parse_results!(config, data, model)
        process_results!(config, data)

        @test sum(abs, get_raw_result(data, :pflow_dc)) > 0.1

        # Losses are only on power flowing into a bus
        line_loss_rate = config[:line_loss_rate]
        @test compute_result(data, :bus, :elcurt_total) < 1e-6
        @test compute_result(data, :bus, :elserv_total) ≈ compute_result(data, :gen, :egen_total) - line_loss_rate * compute_result(data, :bus, :eflow_in_total)

        @test compute_result(data, :bus, :merchandising_surplus_total) > 10 # Not truly a requirement, except that we want to design our test case so that this is true.

        # Merchandising surplus must not refund the cost of the power lost on the lines
        @test compute_result(data, :bus, :electricity_cost) - compute_result(data, :bus, :merchandising_surplus_total) ≈ compute_result(data, :gen, :electricity_revenue)
        @test abs(compute_welfare(data, :electricity_payments)) < 1e-6
    end

    @testset "With Storage" begin
        config_file = joinpath(@__DIR__, "config", "config_3bus.yml")
        storage_config_file = joinpath(@__DIR__, "config", "config_stor.yml")
        config = read_config(config_file, storage_config_file, log_model_summary=true)
        delete!(config, :build_gen_file)
        delete!(config[:mods], :example_emiscap)
        delete!(config[:mods], :example_summer_emiscap)


        data = read_data(config)
        model = setup_model(config, data)

        optimize!(model)
        # solution_summary(model)

        @test check(config, data, model)

        parse_results!(config, data, model)
        process_results!(config, data)

        @test compute_result(data, :storage, :eloss_total) > 0.0

        @test sum(abs, get_raw_result(data, :pflow_dc)) > 0.1

        # Test that revenue of electricity for generators equals the cost for users
        line_loss_rate = config[:line_loss_rate]
        @test compute_result(data, :bus, :elcurt_total) < 1e-6
        @test compute_result(data, :bus, :elserv_total) ≈ (1 - line_loss_rate) *
            (
                compute_result(data, :gen, :egen_total) - 
                compute_result(data, :storage, :eloss_total)
            )

        @test compute_result(data, :bus, :distribution_cost_total) ≈ 60 * compute_result(data, :bus, :elserv_total)
        @test compute_result(data, :bus, :merchandising_surplus_total) > 10 # Not truly a requirement, except that we want to design our test case so that this is true.

        @test (
            compute_result(data, :bus, :electricity_cost) +
            compute_result(data, :storage, :electricity_cost) +
            -compute_result(data, :bus, :merchandising_surplus_total)
        ) ≈ (
            compute_result(data, :gen, :electricity_revenue) +
            compute_result(data, :storage, :electricity_revenue)
        )
        @test abs(compute_welfare(data, :electricity_payments)) < 1e-6
    end

    @testset "With Load-Side Storage" begin
        config_file = joinpath(@__DIR__, "config", "config_3bus.yml")
        storage_config_file = joinpath(@__DIR__, "config", "config_stor.yml")
        config = read_config(config_file, storage_config_file, log_model_summary=true)
        delete!(config, :build_gen_file)
        delete!(config[:mods], :example_emiscap)
        delete!(config[:mods], :example_summer_emiscap)

        data = read_data(config)
        storage = get_table(data, :storage)
        storage.side .= "load"
        model = setup_model(config, data)

        optimize!(model)

        @test check(config, data, model)

        parse_results!(config, data, model)
        process_results!(config, data)

        @test compute_result(data, :storage, :eloss_total) > 0.0
        @test compute_result(data, :storage, :electricity_revenue) > 0.0

        # Storage charging and discharging are not load served: the generation that reaches load, less what storage
        # loses, is served load
        line_loss_rate = config[:line_loss_rate]
        @test compute_result(data, :bus, :elcurt_total) < 1e-6
        @test compute_result(data, :bus, :elserv_total) ≈ (1 - line_loss_rate) * compute_result(data, :gen, :egen_total) -
            compute_result(data, :storage, :eloss_total)
        @test compute_result(data, :bus, :distribution_cost_total) ≈ 60 * compute_result(data, :bus, :elserv_total)

        # Storage's electricity is paid for once, by storage, not again in the bus electricity cost
        @test (
            compute_result(data, :bus, :electricity_cost) +
            compute_result(data, :storage, :electricity_cost) +
            -compute_result(data, :bus, :merchandising_surplus_total)
        ) ≈ (
            compute_result(data, :gen, :electricity_revenue) +
            compute_result(data, :storage, :electricity_revenue)
        )
        @test abs(compute_welfare(data, :electricity_payments)) < 1e-6
    end

    @testset "With Generation Standards" begin
        config_file = joinpath(@__DIR__, "config", "config_3bus.yml")
        # storage_config_file = joinpath(@__DIR__, "config", "config_stor.yml")
        gs_config_file = joinpath(@__DIR__, "config", "config_3bus_rps.yml")
        config = read_config(config_file, gs_config_file, log_model_summary=true)
        delete!(config[:mods], :stor)
        # delete!(config[:mods], :example_rps_gentype)
        # delete!(config[:mods], :example_emiscap)
        # delete!(config[:mods], :example_summer_emiscap)


        data = read_data(config)
        model = setup_model(config, data)

        optimize!(model)
        # solution_summary(model)

        @test check(config, data, model)

        parse_results!(config, data, model)
        process_results!(config, data)

        @test sum(abs, get_raw_result(data, :pflow_dc)) > 0.1

        # Test that revenue of electricity for generators equals the cost for users
        line_loss_rate = config[:line_loss_rate]
        @test compute_result(data, :bus, :elcurt_total) < 1e-6
        
        @test compute_result(data, :bus, :distribution_cost_total) ≈ 60 * compute_result(data, :bus, :elserv_total)
        @test compute_result(data, :bus, :merchandising_surplus_total) > 10 # Not truly a requirement, except that we want to design our test case so that this is true.

        @test -1e-6 < compute_welfare(data, :electricity_payments) < 1e-6
    end

    @testset "With Emis Caps" begin
        config_file = joinpath(@__DIR__, "config", "config_3bus.yml")
        storage_config_file = joinpath(@__DIR__, "config", "config_stor.yml")
        config = read_config(config_file, storage_config_file, log_model_summary=true)
        delete!(config[:mods], :example_emiscap)
        delete!(config[:mods], :example_summer_emiscap)


        data = read_data(config)
        model = setup_model(config, data)

        optimize!(model)
        # solution_summary(model)

        @test check(config, data, model)

        parse_results!(config, data, model)
        process_results!(config, data)

        @test compute_result(data, :storage, :eloss_total) > 0.0

        @test sum(abs, get_raw_result(data, :pflow_dc)) > 0.1

        # Test that revenue of electricity for generators equals the cost for users
        line_loss_rate = config[:line_loss_rate]
        @test compute_result(data, :bus, :elcurt_total) < 1e-6
        @test compute_result(data, :bus, :elserv_total) ≈ (1 - line_loss_rate) *
            (
                compute_result(data, :gen, :egen_total) - 
                compute_result(data, :storage, :eloss_total)
            )

        @test compute_result(data, :bus, :distribution_cost_total) ≈ 60 * compute_result(data, :bus, :elserv_total)
        # @test compute_result(data, :bus, :merchandising_surplus_total) > 10 # Not truly a requirement, except that we want to design our test case so that this is true.

        @test (
            compute_result(data, :bus, :electricity_cost) +
            compute_result(data, :storage, :electricity_cost) +
            -compute_result(data, :bus, :merchandising_surplus_total)
        ) ≈ (
            compute_result(data, :gen, :electricity_revenue) +
            compute_result(data, :storage, :electricity_revenue)
        )
        @test abs(compute_welfare(data, :electricity_payments)) < 1e-6
    end

    # @testset "With Storage and Reserve Requirements" begin
    #     config_file = joinpath(@__DIR__, "config", "config_3bus.yml")
    #     storage_config_file = joinpath(@__DIR__, "config", "config_stor.yml")
    #     rr_config_file = joinpath(@__DIR__, "config", "config_3bus_reserve_req.yml")
    #     config = read_config(config_file, storage_config_file, rr_config_file, log_model_summary=true)
    #     # delete!(config, :build_gen_file)
    #     delete!(config[:mods], :example_emiscap)
    #     delete!(config[:mods], :example_summer_emiscap)
        
    #     data = read_data(config)

    #     gen = get_table(data, :gen)
    #     filter!(row->!(row.build_status == "unbuilt" && row.bus_idx == 2), gen)

    #     model = setup_model(config, data)

    #     optimize!(model)

    #     @test check(config, data, model)

    #     parse_results!(config, data, model)
    #     process_results!(config, data)

    #     @test sum(abs, get_raw_result(data, :pflow_dc)) > 0.1


    #     # Test that revenue of electricity for generators equals the cost for users
    #     line_loss_rate = config[:line_loss_rate]
    #     @test compute_result(data, :bus, :elcurt_total) < 1e-6
    #     @test compute_result(data, :bus, :elserv_total) ≈ (1 - line_loss_rate) *
    #         (
    #             compute_result(data, :gen, :egen_total) - 
    #             compute_result(data, :storage, :eloss_total)
    #         )

    #     @test compute_result(data, :bus, :distribution_cost_total) ≈ 60 * compute_result(data, :bus, :elserv_total)
    #     @test compute_result(data, :bus, :merchandising_surplus_total) > 10 # Not truly a requirement, except that we want to design our test case so that this is true.

    #     @test (
    #         compute_result(data, :bus, :electricity_cost) +
    #         compute_result(data, :storage, :electricity_cost) +
    #         -compute_result(data, :bus, :merchandising_surplus_total)
    #     ) ≈ (
    #         compute_result(data, :gen, :electricity_revenue) +
    #         compute_result(data, :storage, :electricity_revenue)
    #     )
    # end
end