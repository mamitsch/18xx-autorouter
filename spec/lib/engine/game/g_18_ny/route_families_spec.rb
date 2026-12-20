# frozen_string_literal: true

require 'spec_helper'
require './spec/support/route_family_helpers'

describe Engine::Game::G18NY::Game do
  include RouteFamilyHelpers

  it 'finds the best routes by route families' do
    expect_families_to_match_walk('public/fixtures/18NY/110841.json', [1081, 1180])
  end
end
