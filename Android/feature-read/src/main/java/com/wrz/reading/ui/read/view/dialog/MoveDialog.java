package com.wrz.reading.ui.read.view.dialog;

import android.content.Context;
import android.widget.TextView;

import androidx.annotation.NonNull;
import androidx.recyclerview.widget.LinearLayoutManager;
import androidx.recyclerview.widget.RecyclerView;

import com.wrz.reading.featureread.R;
import com.wrz.reading.common.BaseDialog;
import com.wrz.reading.common.TvFocusHelper;
import com.wrz.reading.ui.read.adapter.MoveTargetAdapter;

import java.util.ArrayList;
import java.util.List;

/**
 * 移动漫画到集合的选择对话框：列表展示全部可选目标集合，点选后通过 listener 回调目标。
 */
public class MoveDialog extends BaseDialog {

    List<MoveTargetAdapter.MoveTarget> targets;

    onClickListener listener;

    public MoveDialog(@NonNull Context context, List<MoveTargetAdapter.MoveTarget> targets) {
        super(context);
        this.targets = targets;
    }

    @Override
    public int getLayoutId() {
        return R.layout.dialog_move_to_collection;
    }

    @Override
    public void initView() {
        TextView subtitleView = findId(R.id.move_dialog_subtitle);
        RecyclerView listView = findId(R.id.move_target_list);

        subtitleView.setText(getContext().getString(R.string.select_target_collection));

        listView.setLayoutManager(new LinearLayoutManager(getContext()));
        MoveTargetAdapter adapter = new MoveTargetAdapter(targets);
        listView.setAdapter(adapter);


        adapter.setOnItemClickListener((target -> {
            listener.onItemClick(target);
            this.dismiss();
        }));
        findId(R.id.move_btn_cancel).setOnClickListener(v -> this.dismiss());
        // 创建新集合：创建后刷新目标列表
        findId(R.id.move_btn_create).setOnClickListener(v -> {
            listener.onCreate();
            this.dismiss();
        });
    }

    public interface onClickListener {
        void onItemClick(MoveTargetAdapter.MoveTarget target);

        void onCreate();
    }

    @Override
    public void onShow() {
        super.onShow();
        if (getContext().getResources().getBoolean(R.bool.is_tv)) {
            TvFocusHelper.focusFirstIfNeeded(findId(R.id.move_target_list));
        }
    }


    public void setListener(onClickListener listener) {
        this.listener = listener;
    }

    public void setMoveTitle(String title) {
        setText(R.id.move_dialog_title, title);
    }
}
