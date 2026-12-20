# frozen_string_literal: true

require 'spec_helper'
require './spec/support/route_family_helpers'

describe Engine::Game::G18ChesapeakeOffTheRails::Game do
  include RouteFamilyHelpers

  it 'finds the best routes by route families' do
    fixture = 'public/fixtures/18ChesapeakeOfftheRails/18ChesapeakeOfftheRails_game_end_stock_market.json'
    expect_families_to_match_walk(fixture, [475, 501])
  end
end
