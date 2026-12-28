def test_nothing_is_lost_or_doubled_on_a_bad_network(database):
    """A short run of the simulation; the README has the longer one."""
    from fireledger import simulate
    result = simulate.run(phones=4, actions=30, seed=11, kills=1)
    assert result["phones equal to server"] == 4 and result["server killed"] == 1
    assert result["faults"].get("cut before the server", 0) > 0
