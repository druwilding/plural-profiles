module Journal
  # Taking a community off the Write page's "Post to" list (from Manage). Only
  # our list: it changes nothing on Dreamwidth, and posting there again puts
  # it back.
  class CommunitiesController < ApplicationController
    before_action :set_connection

    def destroy
      @connection.forget_community!(params[:name])
      redirect_to journal_dw_connection_path(@connection), notice: "Removed #{params[:name]} from “Post to”."
    end
  end
end
